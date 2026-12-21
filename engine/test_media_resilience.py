import asyncio
import importlib
import os
import sys
import tempfile
import types
import unittest


def install_stubs():
    audioop = types.ModuleType("audioop")
    audioop.tomono = lambda data, width, left, right: data
    audioop.ratecv = lambda data, width, channels, inrate, outrate, state: (data, state)
    sys.modules.setdefault("audioop", audioop)
    bumble = types.ModuleType("bumble")
    a2dp = types.ModuleType("bumble.a2dp")
    class SbcMediaCodecInformation:
        class SamplingFrequency: pass
        class ChannelMode: pass
        class BlockLength: pass
        class Subbands: pass
        class AllocationMethod: pass
    a2dp.A2DP_SBC_CODEC_TYPE = 0
    a2dp.SbcMediaCodecInformation = SbcMediaCodecInformation
    a2dp.make_audio_source_service_sdp_records = lambda value: []
    avdtp = types.ModuleType("bumble.avdtp")
    class MediaPacketPump:
        def __init__(self, packets):
            self.packets = packets
            self.pump_task = None
            self.completed = asyncio.Event()
        async def start(self, channel):
            async def run():
                try:
                    async for packet in self.packets:
                        channel.write(bytes(packet))
                finally:
                    self.completed.set()
            self.pump_task = asyncio.create_task(run())
        async def stop(self):
            if self.pump_task is not None:
                self.pump_task.cancel()
                try:
                    await self.pump_task
                except asyncio.CancelledError:
                    pass
                self.pump_task = None
    class MediaCodecCapabilities:
        def __init__(self, **kwargs): pass
    class ServiceCapabilities:
        def __init__(self, *args, **kwargs): pass
    avdtp.AVDTP_AUDIO_MEDIA_TYPE = 0
    avdtp.AVDTP_MEDIA_TRANSPORT_SERVICE_CATEGORY = 1
    avdtp.AVDTP_MEDIA_CODEC_SERVICE_CATEGORY = 7
    avdtp.MediaCodecCapabilities = MediaCodecCapabilities
    avdtp.MediaPacketPump = MediaPacketPump
    avdtp.Protocol = type("Protocol", (), {})
    avdtp.ServiceCapabilities = ServiceCapabilities
    avdtp.find_avdtp_service_with_connection = None
    core = types.ModuleType("bumble.core")
    core.BT_BR_EDR_TRANSPORT = 1
    crypto = types.ModuleType("bumble.crypto")
    crypto.EccKey = type("EccKey", (), {"__module__": "bumble.crypto.cryptography"})
    device = types.ModuleType("bumble.device")
    device.Device = type("Device", (), {})
    device.DeviceConfiguration = type("DeviceConfiguration", (), {})
    hci = types.ModuleType("bumble.hci")
    hci.Address = type("Address", (), {})
    keys = types.ModuleType("bumble.keys")
    keys.JsonKeyStore = type("JsonKeyStore", (), {})
    pairing = types.ModuleType("bumble.pairing")
    pairing.PairingConfig = type("PairingConfig", (), {})
    pairing.PairingDelegate = type("PairingDelegate", (), {"NO_OUTPUT_NO_INPUT": 0})
    rtp = types.ModuleType("bumble.rtp")
    class MediaPacket:
        def __bytes__(self): return b"RTP"
    rtp.MediaPacket = MediaPacket
    transport = types.ModuleType("bumble.transport")
    common = types.ModuleType("bumble.transport.common")
    common.StreamPacketSink = type("StreamPacketSink", (), {})
    common.StreamPacketSource = type("StreamPacketSource", (), {})
    common.Transport = type("Transport", (), {})
    modules = {
        "bumble": bumble, "bumble.a2dp": a2dp, "bumble.avdtp": avdtp,
        "bumble.core": core, "bumble.crypto": crypto, "bumble.device": device,
        "bumble.hci": hci, "bumble.keys": keys, "bumble.pairing": pairing,
        "bumble.rtp": rtp, "bumble.transport": transport,
        "bumble.transport.common": common,
    }
    for name, module in modules.items():
        sys.modules[name] = module


install_stubs()
sys.path.insert(0, os.path.dirname(__file__))
main = importlib.import_module("main")


class FifoTests(unittest.TestCase):
    def test_idle_fifo_returns_silence_instead_of_waiting_forever(self):
        async def run():
            with tempfile.TemporaryDirectory() as directory:
                reader = main.FifoPcmReader(os.path.join(directory, "pcm.fifo"))
                reader.start()
                reader.set_streaming(True)
                try:
                    block = await asyncio.wait_for(reader.read_exact(4096), 0.2)
                    self.assertEqual(block, bytes(4096))
                    self.assertEqual(reader.silence_bytes, 4096)
                finally:
                    reader.close()
        asyncio.run(run())

    def test_fifo_backpressure_preserves_queued_bytes(self):
        async def run():
            with tempfile.TemporaryDirectory() as directory:
                reader = main.FifoPcmReader(os.path.join(directory, "pcm.fifo"), max_buffer=4096)
                reader.start()
                writer = os.open(reader.path, os.O_WRONLY | os.O_NONBLOCK)
                payload = bytes((i % 251 for i in range(8192)))
                try:
                    reader.set_streaming(True)
                    written = os.write(writer, payload)
                    self.assertGreater(written, 4096)
                    for _ in range(100):
                        if len(reader.buffer) == 4096:
                            break
                        await asyncio.sleep(0.002)
                    self.assertEqual(len(reader.buffer), 4096)
                    self.assertTrue(reader.reader_paused)
                    self.assertEqual(reader.dropped_bytes, 0)
                    first = await reader.read_exact(4096)
                    self.assertEqual(first, payload[:4096])
                    second = await asyncio.wait_for(reader.read_exact(4096), 0.2)
                    self.assertEqual(second, payload[4096:written])
                finally:
                    os.close(writer)
                    reader.close()
        asyncio.run(run())


class PumpTests(unittest.TestCase):
    def test_each_start_gets_fresh_generator_and_remote_suspend_callback(self):
        async def run():
            calls, suspends = [], []
            counters = {"rtp_packets_written": 0, "rtp_bytes_written": 0,
                        "rtp_last_packet_time": None, "pump_starts": 0}
            class Channel:
                peer_mtu = 1000
                def write(self, data): pass
            def factory():
                calls.append(len(calls) + 1)
                async def packets():
                    while True:
                        yield b"packet"
                        await asyncio.sleep(0.001)
                return packets()
            pump = main.ResumableMediaPacketPump(factory, counters, lambda: suspends.append(True))
            channel = Channel()
            await pump.start(channel)
            await asyncio.sleep(0.01)
            await pump.stop()
            self.assertEqual(len(calls), 1)
            self.assertEqual(len(suspends), 1)
            await pump.start(channel)
            await asyncio.sleep(0.01)
            self.assertEqual(len(calls), 2)
            self.assertEqual(counters["pump_starts"], 2)
            self.assertGreater(counters["rtp_packets_written"], 0)
            pump.stop_locally()
            await pump.stop()
            self.assertEqual(len(suspends), 1)
        asyncio.run(run())


if __name__ == "__main__":
    unittest.main()
