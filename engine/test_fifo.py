import asyncio
import os
import tempfile
import unittest

from main import FifoPcmReader


class FifoReaderTests(unittest.TestCase):
    def test_fifo_is_drained_while_disconnected_and_delivers_when_streaming(self):
        async def exercise():
            with tempfile.TemporaryDirectory() as directory:
                path = os.path.join(directory, "pcm.fifo")
                reader = FifoPcmReader(path, max_buffer=4096)
                reader.start()
                writer = os.open(path, os.O_WRONLY | os.O_NONBLOCK)
                try:
                    os.write(writer, b"discard-me")
                    await asyncio.sleep(0.05)
                    self.assertEqual(len(reader.buffer), 0)
                    self.assertGreater(reader.dropped_bytes, 0)

                    reader.set_streaming(True)
                    os.write(writer, b"pcm-data")
                    received = await asyncio.wait_for(reader.read_exact(8), timeout=1)
                    self.assertEqual(received, b"pcm-data")

                    reader.set_streaming(False)
                    self.assertEqual(len(reader.buffer), 0)
                finally:
                    os.close(writer)
                    reader.close()

        asyncio.run(exercise())


if __name__ == "__main__":
    unittest.main()
