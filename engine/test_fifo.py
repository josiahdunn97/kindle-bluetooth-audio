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

    def test_fifo_buffer_is_bounded_and_overrun_is_counted(self):
        async def exercise():
            with tempfile.TemporaryDirectory() as directory:
                path = os.path.join(directory, "pcm.fifo")
                reader = FifoPcmReader(path, max_buffer=16)
                reader.start()
                writer = os.open(path, os.O_WRONLY | os.O_NONBLOCK)
                try:
                    reader.set_streaming(True)
                    payload = bytes(range(32))
                    os.write(writer, payload)
                    for _ in range(100):
                        if len(reader.buffer) == 16:
                            break
                        await asyncio.sleep(0.005)
                    self.assertEqual(bytes(reader.buffer), payload[-16:])
                    self.assertEqual(reader.dropped_bytes, 16)
                finally:
                    os.close(writer)
                    reader.close()

        asyncio.run(exercise())


if __name__ == "__main__":
    unittest.main()
