#!/usr/bin/env python3
"""Standalone Kindle Classic Bluetooth A2DP source.

The process owns the MediaTek HCI transport. KOReader communicates with it
through a localhost HTTP control API; KOReader never loads Bumble or libsbc.
"""
from __future__ import annotations

import argparse
import audioop
import asyncio
import ctypes
import ctypes.util
import json
import logging
import os
import re
import signal
import stat
import threading
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

from bumble.a2dp import (
    A2DP_SBC_CODEC_TYPE,
    make_audio_source_service_sdp_records,
)
from bumble.avdtp import (
    AVDTP_AUDIO_MEDIA_TYPE,
    AVDTP_MEDIA_TRANSPORT_SERVICE_CATEGORY,
    MediaCodecCapabilities,
    MediaPacketPump,
    Protocol as AvdtpProtocol,
    ServiceCapabilities,
    find_avdtp_service_with_connection,
)
from bumble.core import BT_BR_EDR_TRANSPORT
from bumble.crypto import EccKey
from bumble.device import Device, DeviceConfiguration
from bumble.hci import Address
from bumble.keys import JsonKeyStore
from bumble.pairing import PairingConfig, PairingDelegate
from bumble.rtp import MediaPacket
from bumble.transport.common import StreamPacketSink, StreamPacketSource, Transport

from audio import (SbcEncoder, SbcRtpPacketizer, make_local_sbc_capabilities, negotiate_sbc, resolve_sbc_library)

LOG = logging.getLogger("kindle-bta")
DEFAULT_DATA = "/mnt/us/btaudio/data"
DEFAULT_FIFO = "/tmp/kindle_audio.fifo"
DEFAULT_STATUS = "/mnt/us/btaudio/run/engine.status"
API_HOST = "127.0.0.1"
API_PORT = 8321


class AutoAcceptClassicPairing(PairingDelegate):
    """AirPods use Classic SSP Just Works; no keyboard/display is required."""

    def __init__(self):
        super().__init__(io_capability=PairingDelegate.NO_OUTPUT_NO_INPUT)

    async def accept(self):
        return True

    async def compare_numbers(self, number, digits):
        return True

    async def get_number(self):
        return 0

    async def display_number(self, number, digits):
        return None


class FifoPcmReader:
    """Drain PCM while idle; apply back-pressure while an A2DP stream is active."""

    PCM_BYTES_PER_SECOND = 44100 * 2 * 2

    def __init__(self, path: str, max_buffer: int = 32768):
        self.path = path
        self.max_buffer = max(4096, int(max_buffer))
        self.low_water = self.max_buffer // 2
        self.fd = None
        self.buffer = bytearray()
        self.ready = asyncio.Event()
        self.streaming = False
        self.loop = None
        self.dropped_bytes = 0
        self.bytes_read = 0
        self.bytes_delivered = 0
        self.silence_bytes = 0
        self.backpressure_events = 0
        self.reader_paused = False

    def start(self):
        parent = os.path.dirname(self.path) or "."
        os.makedirs(parent, exist_ok=True)
        if not os.path.exists(self.path):
            os.mkfifo(self.path, 0o600)
        if not stat.S_ISFIFO(os.stat(self.path).st_mode):
            raise RuntimeError(f"PCM path is not a FIFO: {self.path}")
        self.fd = os.open(self.path, os.O_RDWR | os.O_NONBLOCK)
        self.loop = asyncio.get_running_loop()
        self._enable_reader()

    def _enable_reader(self):
        if self.fd is not None and self.loop is not None and self.reader_paused:
            self.loop.add_reader(self.fd, self._on_readable)
            self.reader_paused = False
        elif self.fd is not None and self.loop is not None and not self.reader_paused:
            self.loop.add_reader(self.fd, self._on_readable)

    def _pause_reader(self):
        if self.fd is not None and self.loop is not None and not self.reader_paused:
            self.loop.remove_reader(self.fd)
            self.reader_paused = True
            self.backpressure_events += 1

    def _on_readable(self):
        if self.fd is None:
            return
        while True:
            if self.streaming:
                room = self.max_buffer - len(self.buffer)
                if room <= 0:
                    self._pause_reader()
                    break
                amount = min(8192, room)
            else:
                amount = 8192
            try:
                data = os.read(self.fd, amount)
            except BlockingIOError:
                break
            except OSError as error:
                LOG.warning("PCM FIFO read failed: %s", error)
                break
            if not data:
                break
            self.bytes_read += len(data)
            if not self.streaming:
                self.dropped_bytes += len(data)
                continue
            self.buffer.extend(data)
            self.ready.set()
            if len(self.buffer) >= self.max_buffer:
                self._pause_reader()
                break

    def _resume_if_needed(self):
        if self.reader_paused and len(self.buffer) <= self.low_water:
            self._enable_reader()

    def set_streaming(self, enabled: bool):
        self.streaming = bool(enabled)
        if not enabled:
            self.dropped_bytes += len(self.buffer)
            self.buffer.clear()
            self._enable_reader()
        self.ready.set()

    async def read_exact(self, size: int) -> bytes:
        if size <= 0:
            return b""
        deadline = asyncio.get_running_loop().time() + max(
            0.005, size / self.PCM_BYTES_PER_SECOND
        )
        while self.streaming and len(self.buffer) < size:
            self.ready.clear()
            if len(self.buffer) >= size:
                break
            remaining = deadline - asyncio.get_running_loop().time()
            if remaining <= 0:
                break
            try:
                await asyncio.wait_for(self.ready.wait(), timeout=remaining)
            except asyncio.TimeoutError:
                break
        if not self.streaming:
            return bytes(size)
        take = min(size, len(self.buffer))
        result = bytes(self.buffer[:take])
        del self.buffer[:take]
        self._resume_if_needed()
        if take < size:
            missing = size - take
            result += bytes(missing)
            self.silence_bytes += missing
        self.bytes_delivered += size
        return result

    def stats(self):
        return {
            "fifo_buffer_bytes": len(self.buffer),
            "fifo_bytes_read": self.bytes_read,
            "fifo_bytes_delivered": self.bytes_delivered,
            "fifo_dropped_bytes": self.dropped_bytes,
            "fifo_silence_bytes": self.silence_bytes,
            "fifo_backpressure_events": self.backpressure_events,
            "fifo_reader_paused": self.reader_paused,
        }

    def close(self):
        if self.fd is not None:
            try:
                self.loop.remove_reader(self.fd)
            except Exception:
                pass
            os.close(self.fd)
            self.fd = None
        self.reader_paused = False
        self.streaming = False
        self.buffer.clear()


async def open_file_transport(path: str):
    """Open the Kindle STP character device as a Bumble byte-stream transport."""
    file_obj = open(path, "r+b", buffering=0)
    loop = asyncio.get_running_loop()
    read_transport, source = await loop.connect_read_pipe(StreamPacketSource, file_obj)
    write_transport, _ = await loop.connect_write_pipe(asyncio.BaseProtocol, file_obj)

    class FileTransport(Transport):
        async def close(self):
            read_transport.close()
            write_transport.close()
            file_obj.close()

    return FileTransport(source, StreamPacketSink(write_transport))


class PcmNormalizer:
    """Convert fixed 44.1 kHz stereo FIFO PCM to the negotiated SBC PCM format."""

    def __init__(self, reader: FifoPcmReader, sample_rate: int, channels: int):
        self.reader = reader
        self.sample_rate = sample_rate
        self.channels = channels
        self.rate_state = None
        self.buffer = bytearray()

    async def read_exact(self, size: int) -> bytes:
        while len(self.buffer) < size:
            chunk = await self.reader.read_exact(4096)
            if self.channels == 1:
                chunk = audioop.tomono(chunk, 2, 0.5, 0.5)
            if self.sample_rate != 44100:
                chunk, self.rate_state = audioop.ratecv(
                    chunk, 2, self.channels, 44100, self.sample_rate,
                    self.rate_state,
                )
            self.buffer.extend(chunk)
        result = bytes(self.buffer[:size])
        del self.buffer[:size]
        return result


class _CountingRtpChannel:
    def __init__(self, channel, counters):
        self._channel = channel
        self._counters = counters

    def write(self, data):
        self._channel.write(data)
        self._counters["rtp_packets_written"] += 1
        self._counters["rtp_bytes_written"] += len(data)
        self._counters["rtp_last_packet_time"] = time.time()


class ResumableMediaPacketPump:
    """Allocate a fresh Bumble MediaPacketPump/generator for every AVDTP START."""

    def __init__(self, packet_factory, counters, on_remote_suspend):
        self.packet_factory = packet_factory
        self.counters = counters
        self.on_remote_suspend = on_remote_suspend
        self._pump = None
        self._monitor_task = None
        self._local_stop = False
        self.completed = asyncio.Event()
        self.completed.set()
        self.error = None
        self.packets_written = 0
        self.last_packet_time = None

    @property
    def running(self):
        task = getattr(self._pump, "pump_task", None)
        return task is not None and not task.done()

    async def start(self, rtp_channel):
        if self.running:
            LOG.warning("Ignoring duplicate AVDTP media START while pump is running")
            return
        self.completed = asyncio.Event()
        self.error = None
        self._local_stop = False
        self._pump = MediaPacketPump(self.packet_factory())
        await self._pump.start(_CountingRtpChannel(rtp_channel, self.counters))
        self.counters["pump_starts"] += 1
        LOG.info("RTP pump start #%d (fresh generator)", self.counters["pump_starts"])
        self._monitor_task = asyncio.create_task(self._monitor())

    async def _monitor(self):
        task = getattr(self._pump, "pump_task", None)
        try:
            if task is not None:
                await task
        except asyncio.CancelledError:
            raise
        except Exception as error:
            self.error = str(error)
            LOG.exception("RTP media pump failed")
        finally:
            self.packets_written = self.counters["rtp_packets_written"]
            self.last_packet_time = self.counters["rtp_last_packet_time"]
            self.completed.set()

    async def stop(self):
        was_remote = not self._local_stop
        pump = self._pump
        if pump is not None:
            try:
                await pump.stop()
            except asyncio.CancelledError:
                pass
            except Exception as error:
                self.error = str(error)
                LOG.warning("RTP pump stop reported an error: %s", error)
        monitor = self._monitor_task
        if monitor is not None and monitor is not asyncio.current_task():
            try:
                await monitor
            except asyncio.CancelledError:
                pass
        self._pump = None
        self._monitor_task = None
        self.completed.set()
        if was_remote and self.on_remote_suspend is not None:
            self.on_remote_suspend()

    def stop_locally(self):
        self._local_stop = True


class AudioEngine:
    def __init__(self, transport_spec: str, data_dir: str, fifo: str, status_file: str, ready_file: str, sbc_profile: str = "default"):
        self.transport_spec = transport_spec
        self.data_dir = data_dir
        self.fifo_path = fifo
        self.status_file = status_file
        self.ready_file = ready_file
        self.sbc_profile = sbc_profile
        self.transport = None
        self.device = None
        self.connection = None
        self.avdtp = None
        self.stream = None
        self.encoder = None
        self.media_pump = None
        self.packetizer = None
        self.normalizer = None
        self._tearing_down = False
        self._resume_task = None
        self._resume_attempts = 0
        self._media_counters = {
            "rtp_packets_written": 0, "rtp_bytes_written": 0,
            "rtp_last_packet_time": None, "pump_starts": 0,
        }
        # Host-to-controller diagnostics. These are counters only; they do not
        # alter packet contents, queue limits, flow control, or transport timing.
        self._hci_acl_queue = None
        self._hci_transport_sink = None
        self._hci_diag = {
            "hci_acl_send_attempts": 0,
            "hci_acl_send_returns": 0,
            "hci_acl_send_errors": 0,
            "hci_acl_completion_events": 0,
            "hci_acl_packets_completed_reported": 0,
            "hci_transport_write_attempts": 0,
            "hci_transport_write_returns": 0,
            "hci_transport_write_errors": 0,
            "hci_transport_bytes_submitted": 0,
            "hci_transport_acl_write_calls": 0,
            "hci_transport_acl_bytes_submitted": 0,
            "hci_transport_last_write_time": None,
            "hci_transport_last_error": None,
        }
        self.rtp_packets_generated = 0
        self.pcm = FifoPcmReader(fifo)
        self.api = None
        self.discovered = {}
        self.last_device = None
        self.status = {
            "state": "starting", "controller": "not-open",
            "connected": False, "streaming": False,
            "device": None, "last_device": None, "sample_rate": None, "channels": None,
            "codec": None, "sbc_profile": sbc_profile, "channel_mode": None,
            "bitpool": None, "error": None,
            "rtp_packets_generated": 0, "rtp_packets_written": 0,
            "rtp_bytes_written": 0, "pump_starts": 0,
            "rtp_pump_running": False, "rtp_pump_completed": False,
            "rtp_pump_error": None, "rtp_last_packet_time": None,
            "media_health": "idle", **self.pcm.stats(),
        }
        self._shutdown = asyncio.Event()
        self._operation_lock = asyncio.Lock()
        self.media_ready = asyncio.Event()
        self._heartbeat_task = None

    def _hci_diagnostic_status(self):
        result = dict(self._hci_diag)
        queue = self._hci_acl_queue
        if queue is not None:
            result.update({
                "hci_acl_queue_queued": int(queue.queued),
                "hci_acl_queue_completed_total": int(queue.completed),
                "hci_acl_queue_pending": int(queue.pending),
                "hci_acl_queue_in_flight": int(queue._in_flight),
                "hci_acl_queue_waiting": len(queue._packets),
            })
        else:
            result.update({
                "hci_acl_queue_queued": 0,
                "hci_acl_queue_completed_total": 0,
                "hci_acl_queue_pending": 0,
                "hci_acl_queue_in_flight": 0,
                "hci_acl_queue_waiting": 0,
            })

        sink = self._hci_transport_sink
        transport = getattr(sink, "transport", None)
        try:
            result["hci_transport_write_buffer_bytes"] = (
                int(transport.get_write_buffer_size()) if transport is not None else None
            )
        except (AttributeError, OSError, RuntimeError):
            result["hci_transport_write_buffer_bytes"] = None
        return result

    def _install_hci_diagnostics(self):
        """Observe ACL queue completions and writes to the STP byte-stream sink."""
        host = getattr(self.device, "host", None)
        queue = getattr(host, "acl_packet_queue", None)
        sink = getattr(self.transport, "sink", None)
        if host is None or queue is None or sink is None:
            LOG.warning(
                "HCI diagnostics unavailable (host=%s ACL queue=%s sink=%s)",
                host is not None, queue is not None, sink is not None,
            )
            return

        self._hci_acl_queue = queue
        self._hci_transport_sink = sink
        diag = self._hci_diag

        # DataPacketQueue._send is the callback installed by Host during
        # initialization. Wrap that exact callback so we observe the actual
        # ACL queue drain without replacing Host's HCI implementation.
        original_send = queue._send

        def counted_acl_send(packet):
            diag["hci_acl_send_attempts"] += 1
            try:
                result = original_send(packet)
            except Exception:
                diag["hci_acl_send_errors"] += 1
                raise
            diag["hci_acl_send_returns"] += 1
            return result

        queue._send = counted_acl_send

        # The Host calls this when the controller reports Number Of Completed
        # Packets. Keep this separate from queue.completed, which can also
        # increase during local connection flushes.
        original_completed = queue.on_packets_completed

        def counted_acl_completion(packet_count, connection_handle):
            result = original_completed(packet_count, connection_handle)
            diag["hci_acl_completion_events"] += 1
            diag["hci_acl_packets_completed_reported"] += int(packet_count)
            return result

        queue.on_packets_completed = counted_acl_completion

        # StreamPacketSink.write() delegates to asyncio WriteTransport.write().
        # A successful return means accepted by that software transport, not
        # acknowledged by the controller or delivered over the air.
        original_transport_write = sink.on_packet

        def counted_transport_write(packet):
            data = bytes(packet)
            diag["hci_transport_write_attempts"] += 1
            diag["hci_transport_bytes_submitted"] += len(data)
            if data and data[0] == 0x02:  # HCI ACL Data packet indicator
                diag["hci_transport_acl_write_calls"] += 1
                diag["hci_transport_acl_bytes_submitted"] += len(data)
            try:
                result = original_transport_write(packet)
            except Exception as error:
                diag["hci_transport_write_errors"] += 1
                diag["hci_transport_last_error"] = repr(error)
                raise
            diag["hci_transport_write_returns"] += 1
            diag["hci_transport_last_write_time"] = time.time()
            return result

        sink.on_packet = counted_transport_write
        LOG.info(
            "HCI diagnostics installed: ACL queue and STP transport sink observed"
        )
        self.publish_status()

    def publish_status(self):
        self.status.update(self.pcm.stats())
        self.status.update(self._hci_diagnostic_status())
        self.status.update({
            "rtp_packets_generated": self.rtp_packets_generated,
            "rtp_packets_written": self._media_counters["rtp_packets_written"],
            "rtp_bytes_written": self._media_counters["rtp_bytes_written"],
            "pump_starts": self._media_counters["pump_starts"],
            "rtp_last_packet_time": self._media_counters["rtp_last_packet_time"],
            "rtp_pump_running": bool(self.media_pump and self.media_pump.running),
            "rtp_pump_completed": bool(self.media_pump and self.media_pump.completed.is_set()),
            "rtp_pump_error": self.media_pump.error if self.media_pump else None,
        })
        os.makedirs(os.path.dirname(self.status_file) or ".", exist_ok=True)
        tmp = self.status_file + ".tmp"
        with open(tmp, "w", encoding="utf-8") as output:
            json.dump(self.status, output)
        os.replace(tmp, self.status_file)

    def set_status(self, **values):
        self.status.update(values)
        self.publish_status()

    async def open_controller(self):
        if not self.transport_spec.startswith("file:"):
            raise RuntimeError("Only file:/dev/stpbt transport is enabled on Colorsoft")
        path = self.transport_spec[5:]
        self.transport = await asyncio.wait_for(open_file_transport(path), timeout=10)
        # Configure Classic/LE before constructing Device. Bumble copies these
        # values into its Host-facing state during __init__; mutating the public
        # attributes afterward does not reliably configure the controller.
        device_config = DeviceConfiguration(
            name="Kindle Audio",
            classic_enabled=True,
            le_enabled=False,
            connectable=True,
            discoverable=True,
        )
        self.device = Device.from_config_with_hci(
            device_config, self.transport.source, self.transport.sink
        )
        self.device.keystore = JsonKeyStore(
            namespace=None, filename=os.path.join(self.data_dir, "pairing_keys.json")
        )
        self.device.pairing_config_factory = lambda connection=None: PairingConfig(
            sc=True,
            mitm=False,
            bonding=True,
            delegate=AutoAcceptClassicPairing(),
        )
        # Bumble's SDP server owns the service-record registry. Each value
        # is a list[ServiceAttribute], as returned by the A2DP helper.
        self.device.sdp_server.service_records[0x00010001] = (
            make_audio_source_service_sdp_records(0x00010001)
        )
        # Device.power_on() performs the HCI reset itself; do not reset twice.
        await asyncio.wait_for(self.device.power_on(), timeout=25)
        # power_on() initializes Host.acl_packet_queue and installs its send
        # callback, so diagnostics must be attached after controller startup.
        self._install_hci_diagnostics()
        await self.device.set_connectable(True)
        await self.device.set_discoverable(True)
        self.pcm.start()
        self.set_status(state="ready", controller="initialized", connected=False)
        LOG.info("MediaTek HCI controller initialized; control API ready")

    async def scan_classic(self, duration: float = 10.0):
        if self.device is None:
            raise RuntimeError("Bluetooth controller is not initialized")
        async with self._operation_lock:
            self.discovered = {}

            def on_result(address, class_of_device, eir_data, rssi):
                addr = str(address)
                name = "Unknown"
                if eir_data:
                    try:
                        raw = eir_data.get(0x09) or eir_data.get(0x08)
                        if raw:
                            name = raw.decode("utf-8", "replace") if isinstance(raw, bytes) else str(raw)
                    except Exception:
                        pass
                self.discovered[addr] = {
                    "address": addr, "name": name, "protocol": "classic",
                    "class_of_device": int(class_of_device), "rssi": int(rssi or -100),
                }

            self.device.on("inquiry_result", on_result)
            self.set_status(state="scanning", error=None)
            try:
                await self.device.start_discovery()
                await asyncio.sleep(max(2.0, min(float(duration), 20.0)))
            finally:
                try:
                    await self.device.stop_discovery()
                except Exception:
                    pass
                self.device.remove_listener("inquiry_result", on_result)
            # Classic inquiry responses often omit the friendly name. Request
            # it only for a small bounded set so a scan cannot hang on sleepers.
            for item in list(self.discovered.values())[:5]:
                if item["name"] == "Unknown":
                    try:
                        item["name"] = await asyncio.wait_for(
                            self.device.request_remote_name(Address(item["address"])),
                            timeout=2,
                        )
                    except Exception:
                        pass
            self.set_status(state="ready")
            return list(self.discovered.values())

    async def connect_and_stream(self, address: str):
        if self.device is None:
            raise RuntimeError("Bluetooth controller is not initialized")
        if not re.fullmatch(r"[0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5}", address):
            raise ValueError("invalid Bluetooth address")
        async with self._operation_lock:
            await self._disconnect_unlocked()
            self.set_status(state="connecting", error=None, device=address)
            try:
                self.connection = await asyncio.wait_for(
                    self.device.connect(address, transport=BT_BR_EDR_TRANSPORT), timeout=30
                )
                await asyncio.wait_for(self.connection.authenticate(), timeout=30)
                await asyncio.wait_for(self.connection.encrypt(), timeout=15)
                self.last_device = address
                self.save_last_device()
                self.set_status(last_device=address)
                version = await asyncio.wait_for(
                    find_avdtp_service_with_connection(self.connection), timeout=15
                )
                if not version:
                    raise RuntimeError("Remote device does not expose an A2DP service")
                self.avdtp = await asyncio.wait_for(
                    AvdtpProtocol.connect(self.connection, version), timeout=15
                )
                endpoints = await asyncio.wait_for(
                    self.avdtp.discover_remote_endpoints(), timeout=15
                )
                sink = self.avdtp.find_remote_sink_by_codec(
                    AVDTP_AUDIO_MEDIA_TYPE, A2DP_SBC_CODEC_TYPE
                )
                if sink is None:
                    raise RuntimeError("Remote device has no SBC A2DP sink endpoint")

                negotiated = negotiate_sbc(sink.capabilities, self.sbc_profile)
                mode_names = {0: "MONO", 1: "DUAL_CHANNEL", 2: "STEREO", 3: "JOINT_STEREO"}
                mode_name = mode_names[negotiated.libsbc_values()["mode"]]
                LOG.info(
                    "SBC profile=%s selected: rate=%d Hz mode=%s bitpool=%d..%d blocks=%d subbands=%d",
                    self.sbc_profile, negotiated.sample_rate,
                    mode_name,
                    negotiated.minimum_bitpool, negotiated.maximum_bitpool,
                    negotiated.blocks, negotiated.subbands,
                )
                self.encoder = SbcEncoder(negotiated)
                self.normalizer = PcmNormalizer(self.pcm, negotiated.sample_rate, negotiated.channels)
                self.packetizer = None
                self.rtp_packets_generated = 0
                self._media_counters.update({
                    "rtp_packets_written": 0, "rtp_bytes_written": 0,
                    "rtp_last_packet_time": None, "pump_starts": 0,
                })
                local_caps = make_local_sbc_capabilities()
                pump = ResumableMediaPacketPump(
                    self._packets, self._media_counters, self._on_remote_suspend
                )
                self.media_pump = pump
                source = self.avdtp.add_source(local_caps, pump)
                selected_codec = MediaCodecCapabilities(
                    media_type=AVDTP_AUDIO_MEDIA_TYPE,
                    media_codec_type=A2DP_SBC_CODEC_TYPE,
                    media_codec_information=negotiated.as_bumble_codec(),
                )
                source.configuration = [
                    ServiceCapabilities(AVDTP_MEDIA_TRANSPORT_SERVICE_CATEGORY),
                    selected_codec,
                ]
                self.stream = await asyncio.wait_for(
                    self.avdtp.create_stream(source, sink), timeout=20
                )
                self.media_ready.clear()
                self.pcm.set_streaming(True)
                await asyncio.wait_for(self.stream.start(), timeout=15)
                # Do not report streaming until the RTP channel is open and
                # its peer MTU has been applied to the SBC packetizer.
                await asyncio.wait_for(self.media_ready.wait(), timeout=5)
                self.set_status(
                    state="streaming", connected=True, streaming=True,
                    device=address, sample_rate=negotiated.sample_rate,
                    channels=negotiated.channels, codec="SBC",
                    sbc_profile=self.sbc_profile,
                    channel_mode=mode_name,
                    bitpool=negotiated.maximum_bitpool,
                    error=None,
                )
                return self.status
            except Exception as error:
                self.set_status(state="error", connected=False, streaming=False,
                                error=str(error))
                await self._disconnect_unlocked()
                self.set_status(state="error", error=str(error), connected=False, streaming=False)
                raise

    def _packets(self):
        """Return a fresh async generator for each START; keep RTP packetizer."""
        async def generate():
            stream = self.stream
            if stream is None or stream.rtp_channel is None:
                raise RuntimeError("A2DP media channel is not open")
            if self.packetizer is None:
                self.packetizer = SbcRtpPacketizer(
                    self.encoder, stream.rtp_channel.peer_mtu
                )
                LOG.info(
                    "A2DP media channel ready: peer MTU=%d, SBC frames/packet=%d",
                    self.packetizer.peer_mtu, self.packetizer.frames_per_packet,
                )
                self.media_ready.set()
            while True:
                frames = []
                for _ in range(self.packetizer.frames_per_packet):
                    frames.append(await self.normalizer.read_exact(self.encoder.codesize))
                self.rtp_packets_generated += 1
                yield self.packetizer.packet(frames)
        return generate()

    def _on_remote_suspend(self):
        if self._tearing_down or self.stream is None:
            return
        self.set_status(streaming=False, media_health="suspended")
        if self._resume_task is None or self._resume_task.done():
            self._resume_task = asyncio.create_task(self._resume_after_remote_suspend())

    async def _resume_after_remote_suspend(self):
        await asyncio.sleep(0.35)
        if self._tearing_down or self.stream is None:
            return
        if getattr(self.stream, "state", None) != 2:
            LOG.info("Not auto-resuming A2DP: stream state=%s", getattr(self.stream, "state", None))
            return
        if self._resume_attempts >= 3:
            LOG.warning("A2DP auto-resume limit reached (3 attempts)")
            self.set_status(streaming=False, media_health="suspended")
            return
        self._resume_attempts += 1
        attempt = self._resume_attempts
        LOG.warning("Remote AVDTP SUSPEND; attempting bounded START recovery %d/3", attempt)
        try:
            await asyncio.wait_for(self.stream.start(), timeout=8)
            await asyncio.sleep(0.25)
            if self.media_pump is None or not self.media_pump.running:
                raise RuntimeError("A2DP START returned but RTP pump is not running")
            self._resume_attempts = 0
            self.set_status(state="streaming", connected=True, streaming=True,
                            media_health="active", error=None)
            LOG.info("A2DP media resumed after remote SUSPEND")
        except Exception as error:
            LOG.warning("A2DP auto-resume %d/3 failed: %s", attempt, error)
            if self._resume_attempts < 3 and not self._tearing_down:
                await asyncio.sleep(0.5)
                self._resume_task = asyncio.create_task(self._resume_after_remote_suspend())
            else:
                self.set_status(streaming=False, media_health="suspended", error=str(error))

    async def disconnect(self):
        # Serialize API disconnects with scans and connection setup/teardown.
        async with self._operation_lock:
            await self._disconnect_unlocked()

    async def _disconnect_unlocked(self):
        self._tearing_down = True
        if self._resume_task is not None:
            self._resume_task.cancel()
            self._resume_task = None
        if self.media_pump is not None:
            self.media_pump.stop_locally()
        self.pcm.set_streaming(False)
        if self.stream is not None:
            try:
                if getattr(self.stream, "state", None) == 3:
                    await asyncio.wait_for(self.stream.stop(), timeout=3)
                if getattr(self.stream, "state", None) in (2, 3):
                    await asyncio.wait_for(self.stream.close(), timeout=3)
            except Exception as error:
                LOG.warning("A2DP stream teardown: %s", error)
            self.stream = None
        if self.encoder is not None:
            try:
                self.encoder.close()
            except Exception:
                pass
            self.encoder = None
        if self.connection is not None:
            try:
                await asyncio.wait_for(self.connection.disconnect(), timeout=5)
            except Exception:
                pass
            self.connection = None
        self.avdtp = None
        self.media_pump = None
        self.packetizer = None
        self.normalizer = None
        self._resume_attempts = 0
        self._tearing_down = False
        self.set_status(
            state="ready" if self.device is not None else "stopped",
            connected=False, streaming=False, device=None,
            sample_rate=None, channels=None, codec=None,
        )

    def load_last_device(self):
        path = os.path.join(self.data_dir, "last_device.json")
        try:
            with open(path, "r", encoding="utf-8") as source:
                data = json.load(source)
            address = data.get("address")
            if isinstance(address, str) and re.fullmatch(
                r"[0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5}", address
            ):
                self.last_device = address
                self.status["last_device"] = address
        except (OSError, ValueError, TypeError):
            self.last_device = None

    def save_last_device(self):
        if not self.last_device:
            return
        path = os.path.join(self.data_dir, "last_device.json")
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as output:
            json.dump({"address": self.last_device}, output)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)

    async def reconnect_last(self):
        if not self.last_device:
            self.load_last_device()
        if not self.last_device:
            raise RuntimeError("No previously paired device is saved")
        return await self.connect_and_stream(self.last_device)

    async def run(self):
        os.makedirs(self.data_dir, mode=0o700, exist_ok=True)
        try:
            os.chmod(self.data_dir, 0o700)
        except OSError:
            pass
        self.load_last_device()
        await self.open_controller()
        self.api = ControlServer(self)
        self.api.start()
        self._heartbeat_task = asyncio.create_task(self._heartbeat())
        self.set_status(state="ready", api=f"http://{API_HOST}:{API_PORT}")
        ready_tmp = self.ready_file + ".tmp"
        with open(ready_tmp, "w", encoding="utf-8") as marker:
            marker.write("ready\\n")
        os.replace(ready_tmp, self.ready_file)
        await self._shutdown.wait()

    async def _heartbeat(self):
        while True:
            await asyncio.sleep(2)
            # Refresh live FIFO/RTP counters, not merely the status-file mtime.
            try:
                self.publish_status()
            except OSError as error:
                LOG.warning("Could not refresh engine status: %s", error)

    async def close(self):
        # Make the GStreamer wrapper fall back before closing the FIFO reader.
        try:
            os.unlink(self.ready_file)
        except FileNotFoundError:
            pass
        self.set_status(state="stopping")
        if self._heartbeat_task:
            self._heartbeat_task.cancel()
            try:
                await self._heartbeat_task
            except asyncio.CancelledError:
                pass
            self._heartbeat_task = None
        if self.api:
            self.api.stop()
            self.api = None
        await self.disconnect()
        self.pcm.close()
        if self.transport:
            await self.transport.close()
            self.transport = None
        self.set_status(state="stopped", controller="closed")


class ControlHandler(BaseHTTPRequestHandler):
    engine: AudioEngine = None

    def log_message(self, fmt, *args):
        LOG.debug("HTTP " + fmt, *args)

    def send_json(self, data, code=200):
        body = json.dumps(data).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/status":
            self.send_json(self.engine.status)
            return
        if parsed.path == "/scan":
            future = asyncio.run_coroutine_threadsafe(
                self.engine.scan_classic(10), self.engine_loop
            )
            try:
                self.send_json({"ok": True, "devices": future.result(timeout=25)})
            except Exception as error:
                self.send_json({"ok": False, "error": str(error)}, 500)
            return
        if parsed.path == "/reconnect":
            future = asyncio.run_coroutine_threadsafe(
                self.engine.reconnect_last(), self.engine_loop
            )
            try:
                self.send_json({"ok": True, "status": future.result(timeout=180)})
            except Exception as error:
                self.send_json({"ok": False, "error": str(error)}, 500)
            return
        if parsed.path == "/disconnect":
            future = asyncio.run_coroutine_threadsafe(
                self.engine.disconnect(), self.engine_loop
            )
            try:
                future.result(timeout=10)
                self.send_json({"ok": True})
            except Exception as error:
                self.send_json({"ok": False, "error": str(error)}, 500)
            return
        if parsed.path == "/connect":
            query = parse_qs(parsed.query)
            address = (query.get("addr") or [""])[0]
            if not address:
                self.send_json({"ok": False, "error": "addr is required"}, 400)
                return
            future = asyncio.run_coroutine_threadsafe(
                self.engine.connect_and_stream(address), self.engine_loop
            )
            try:
                self.send_json({"ok": True, "status": future.result(timeout=180)})
            except Exception as error:
                self.send_json({"ok": False, "error": str(error)}, 500)
            return
        self.send_json({"ok": False, "error": "not found"}, 404)


class ControlServer:
    def __init__(self, engine: AudioEngine):
        self.engine = engine
        self.server = None
        self.thread = None

    def start(self):
        loop = asyncio.get_running_loop()
        handler = type("EngineControlHandler", (ControlHandler,), {
            "engine": self.engine, "engine_loop": loop,
        })
        self.server = ThreadingHTTPServer((API_HOST, API_PORT), handler)
        self.server.daemon_threads = True
        self.server.block_on_close = False
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def stop(self):
        if self.server:
            self.server.shutdown()
            self.server.server_close()
            self.server = None
        if self.thread:
            self.thread.join(timeout=3)
            self.thread = None


def preflight(transport: str):
    if not transport.startswith("file:"):
        raise RuntimeError("transport must be file:/dev/stpbt")
    path = transport[5:]
    if not os.path.exists(path):
        raise RuntimeError(f"Bluetooth transport does not exist: {path}")
    if not stat.S_ISCHR(os.stat(path).st_mode):
        raise RuntimeError(f"Bluetooth transport is not a character device: {path}")
    if not os.access(path, os.R_OK | os.W_OK):
        raise RuntimeError(f"Bluetooth transport is not readable/writable: {path}")
    if EccKey.__module__ != "bumble.crypto.cryptography":
        raise RuntimeError(
            "Bumble's pure-Python crypto fallback is disabled for pairing; "
            "the bundled cryptography wheel did not load"
        )
    library = resolve_sbc_library()
    ctypes.CDLL(library)
    LOG.info(
        "Preflight passed: Bumble, cryptography, libsbc (%s), and %s are available",
        library, path,
    )


async def async_main(args):
    engine = AudioEngine(args.transport, args.data_dir, args.fifo, args.status_file, args.ready_file, args.sbc_profile)
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            loop.add_signal_handler(sig, engine._shutdown.set)
        except NotImplementedError:
            pass
    try:
        await engine.run()
    finally:
        await engine.close()
        if args.ready_file:
            try:
                os.unlink(args.ready_file)
            except OSError:
                pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--preflight", action="store_true")
    parser.add_argument("--transport", default="file:/dev/stpbt")
    parser.add_argument("--ready-file", default="/mnt/us/btaudio/run/engine.ready")
    parser.add_argument("--status-file", default=DEFAULT_STATUS)
    parser.add_argument("--data-dir", default=DEFAULT_DATA)
    parser.add_argument("--fifo", default=DEFAULT_FIFO)
    parser.add_argument("--log-level", default="INFO")
    parser.add_argument(
        "--sbc-profile", choices=("default", "A", "B", "C"),
        default=os.environ.get("BTA_SBC_PROFILE", "default"),
        help="SBC experiment profile: A=44.1k joint, B=48k joint, C=44.1k stereo",
    )
    args = parser.parse_args()
    logging.basicConfig(
        level=getattr(logging, args.log_level.upper(), logging.INFO),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    if args.preflight:
        preflight(args.transport)
        return
    os.makedirs(os.path.dirname(args.ready_file) or ".", exist_ok=True)
    try:
        asyncio.run(async_main(args))
    except Exception as error:
        LOG.exception("Bluetooth engine failed: %s", error)
        raise
    finally:
        try:
            os.unlink(args.ready_file)
        except OSError:
            pass


if __name__ == "__main__":
    main()
