import asyncio
import os
import tempfile
import unittest

from main import FifoPcmReader


class FifoReaderTests(unittest.TestCase):
    def test_fifo_drains_when_disconnected_and_delivers_when_streaming(self):
        async def exercise():
            with tempfile.TemporaryDirectory() as directory:
                path = os.path.join(directory, "pcm.fifo")
                reader = FifoPcmReader(path, max_buffer=4096)
                reader.start()
                writer = os.open(path, os.O_WRONLY | os.O_NONBLOCK)
                try:
                    os.write(writer, b"discard-me")
                    await asyncio.sleep(0.05)
                    self.assertEqual(reader.buffer, bytearray())
                    self.assertEqual(reader.dropped_bytes, 10)

                    reader.set_streaming(True)
                    os.write(writer, b"pcm-data")
                    received = await asyncio.wait_for(reader.read_exact(8), timeout=1)
                    self.assertEqual(received, b"pcm-data")

                    reader.set_streaming(False)
                    self.assertEqual(reader.buffer, bytearray())
                finally:
                    os.close(writer)
                    reader.close()

        asyncio.run(exercise())

    def test_fifo_backpressure_pauses_without_discarding_buffered_audio(self):
        async def exercise():
            with tempfile.TemporaryDirectory() as directory:
                path = os.path.join(directory, "pcm.fifo")
                reader = FifoPcmReader(path, max_buffer=4096)
                reader.start()
                writer = os.open(path, os.O_WRONLY | os.O_NONBLOCK)
                try:
                    reader.set_streaming(True)
                    payload = bytes((i % 251 for i in range(8192)))
                    written = os.write(writer, payload)
                    for _ in range(100):
                        if len(reader.buffer) == 4096:
                            break
                        await asyncio.sleep(0.005)
                    self.assertEqual(len(reader.buffer), 4096)
                    self.assertTrue(reader.reader_paused)
                    self.assertEqual(reader.dropped_bytes, 0)
                    first = await reader.read_exact(4096)
                    self.assertEqual(first, payload[:4096])
                    second = await asyncio.wait_for(reader.read_exact(written - 4096), 1)
                    self.assertEqual(second, payload[4096:written])
                    self.assertEqual(reader.dropped_bytes, 0)
                finally:
                    os.close(writer)
                    reader.close()

        asyncio.run(exercise())


if __name__ == "__main__":
    unittest.main()
