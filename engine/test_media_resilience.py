"""Host tests for the media-resilience adapter using real pinned Bumble APIs."""
import asyncio
import os
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import main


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
                    self.assertEqual(await reader.read_exact(4096), payload[:4096])
                    self.assertEqual(
                        await asyncio.wait_for(reader.read_exact(written - 4096), 0.2),
                        payload[4096:written],
                    )
                finally:
                    os.close(writer)
                    reader.close()
        asyncio.run(run())


class PumpTests(unittest.TestCase):
    def test_each_start_gets_fresh_generator_and_remote_suspend_callback(self):
        async def run():
            calls, suspends = [], []
            counters = {
                "rtp_packets_written": 0, "rtp_bytes_written": 0,
                "rtp_last_packet_time": None, "pump_starts": 0,
            }

            class Packet:
                def __init__(self):
                    self.timestamp_seconds = time.time()
                def __bytes__(self):
                    return b"test-rtp"

            class Channel:
                peer_mtu = 1000
                def __init__(self):
                    self.writes = 0
                def write(self, data):
                    self.writes += 1

            def factory():
                calls.append(len(calls) + 1)
                async def packets():
                    while True:
                        yield Packet()
                        await asyncio.sleep(0.002)
                return packets()

            pump = main.ResumableMediaPacketPump(
                factory, counters, lambda: suspends.append(True)
            )
            channel = Channel()
            await pump.start(channel)
            await asyncio.sleep(0.02)
            await pump.stop()
            self.assertEqual(len(calls), 1)
            self.assertEqual(len(suspends), 1)
            await pump.start(channel)
            await asyncio.sleep(0.02)
            self.assertEqual(len(calls), 2)
            self.assertEqual(counters["pump_starts"], 2)
            self.assertGreater(counters["rtp_packets_written"], 0)
            pump.stop_locally()
            await pump.stop()
            self.assertEqual(len(suspends), 1)
        asyncio.run(run())


if __name__ == "__main__":
    unittest.main()
