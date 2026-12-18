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
    """Always drains the PCM FIFO; drops data while disconnected or overrun."""

    def __init__(self, path: str, max_buffer: int = 65536):
        self.path = path
        self.max_buffer = max_buffer
        self.fd = None
        self.buffer = bytearray()
        self.ready = asyncio.Event()
        self.streaming = False
        self.loop = None
        self.dropped_bytes = 0

    def start(self):
        parent = os.path.dirname(self.path) or "."
        os.makedirs(parent, exist_ok=True)
        if not os.path.exists(self.path):
            os.mkfifo(self.path, 0o600)
        if not stat.S_ISFIFO(os.stat(self.path).st_mode):
            raise RuntimeError(f"PCM path is not a FIFO: {self.path}")
        self.fd = os.open(self.path, os.O_RDWR | os.O_NONBLOCK)
        self.loop = asyncio.get_running_loop()
        self.loop.add_reader(self.fd, self._on_readable)

    def _on_readable(self):
        while True:
            try:
                data = os.read(self.fd, 65536)
            except BlockingIOError:
                break
            except OSError as error:
                LOG.warning("PCM FIFO read failed: %s", error)
                break
            if not data:
                break
            if not self.streaming:
                self.dropped_bytes += len(data)
                continue
            self.buffer.extend(data)
            if len(self.buffer) > self.max_buffer:
                excess = len(self.buffer) - self.max_buffer
                del self.buffer[:excess]
                self.dropped_bytes += excess
            self.ready.set()

    def set_streaming(self, enabled: bool):
        self.streaming = bool(enabled)
        if not enabled:
            self.dropped_bytes += len(self.buffer)
            self.buffer.clear()
        self.ready.set()

    async def read_exact(self, size: int) -> bytes:
        while True:
            if not self.streaming:
                await self.ready.wait()
                self.ready.clear()
                continue
            if len(self.buffer) >= size:
                result = bytes(self.buffer[:size])
                del self.buffer[:size]
                return result
            self.ready.clear()
            if len(self.buffer) >= size:
                continue
            await self.ready.wait()

    def close(self):
        if self.fd is not None:
            try:
                self.loop.remove_reader(self.fd)
            except Exception:
                pass
            os.close(self.fd)
            self.fd = None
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
        }
        self._shutdown = asyncio.Event()
        self._operation_lock = asyncio.Lock()
        self.media_ready = asyncio.Event()
        self._heartbeat_task = None

    def publish_status(self):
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
                LOG.info(
                    "SBC profile=%s selected: rate=%d Hz mode=%s bitpool=%d..%d blocks=%d subbands=%d",
                    self.sbc_profile, negotiated.sample_rate,
                    mode_names.get(negotiated.channel_mode, str(negotiated.channel_mode)),
                    negotiated.minimum_bitpool, negotiated.maximum_bitpool,
                    negotiated.blocks, negotiated.subbands,
                )
                self.encoder = SbcEncoder(negotiated)
                normalizer = PcmNormalizer(self.pcm, negotiated.sample_rate, negotiated.channels)
                # The media-channel MTU is not known until the stream is
                # opened. Build the packetizer lazily inside the pump generator,
                # after Bumble has created the RTP L2CAP channel.
                local_caps = make_local_sbc_capabilities()
                pump = MediaPacketPump(self._packets(normalizer))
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
                    channel_mode=mode_names.get(negotiated.channel_mode, str(negotiated.channel_mode)),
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

    async def _packets(self, normalizer: PcmNormalizer):
        # MediaPacketPump starts this generator from LocalSource.start(), which
        # Bumble calls only after Stream.open() has created the RTP channel.
        stream = self.stream
        if stream is None or stream.rtp_channel is None:
            raise RuntimeError("A2DP media channel is not open")
        packetizer = SbcRtpPacketizer(
            self.encoder, stream.rtp_channel.peer_mtu
        )
        LOG.info(
            "A2DP media channel ready: peer MTU=%d, SBC frames/packet=%d",
            packetizer.peer_mtu, packetizer.frames_per_packet,
        )
        self.media_ready.set()
        while True:
            frames = []
            for _ in range(packetizer.frames_per_packet):
                frames.append(await normalizer.read_exact(self.encoder.codesize))
            yield packetizer.packet(frames)

    async def disconnect(self):
        # Serialize API disconnects with scans and connection setup/teardown.
        async with self._operation_lock:
            await self._disconnect_unlocked()

    async def _disconnect_unlocked(self):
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
            try:
                os.utime(self.status_file, None)
            except OSError:
                self.publish_status()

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
