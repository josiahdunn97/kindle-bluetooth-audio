#!/usr/bin/env python3
"""Always-on FIFO drain; discards PCM until an A2DP sender is validated."""
from __future__ import print_function
import argparse
import os
import signal
import stat
import sys
import time
import select

running = True
def stop_signal(_signum, _frame):
    global running
    running = False

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--fifo", default="/tmp/kindle-bluetooth-audio.pcm")
    parser.add_argument("--log", default="/tmp/kindle-bluetooth-audio-pump.log")
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, stop_signal)
    signal.signal(signal.SIGINT, stop_signal)
    if os.path.lexists(args.fifo) and not os.path.exists(args.fifo):
        raise RuntimeError("FIFO path is a dangling symlink")
    if os.path.exists(args.fifo) and not stat.S_ISFIFO(os.stat(args.fifo).st_mode):
        raise RuntimeError("refusing non-FIFO path: " + args.fifo)
    if not os.path.exists(args.fifo):
        os.mkfifo(args.fifo, 0o666)
    # O_RDWR prevents open() waiting for a Bluetooth peer. This process always
    # drains, so the GStreamer writer cannot deadlock while no sink is paired.
    fd = os.open(args.fifo, os.O_RDWR | os.O_NONBLOCK)
    total = 0
    last_report = time.time()
    try:
        with open(args.log, "a") as log:
            log.write("PCM drain started; samples intentionally discarded.\\n")
            log.flush()
            while running:
                try:
                    readable, _, _ = select.select([fd], [], [], 1.0)
                    if readable:
                        chunk = os.read(fd, 16384)
                        if chunk:
                            total += len(chunk)
                except InterruptedError:
                    continue
                now = time.time()
                if now - last_report >= 10:
                    log.write("drained_bytes=%d\\n" % total)
                    log.flush()
                    last_report = now
    finally:
        os.close(fd)
    return 0

if __name__ == "__main__":
    sys.exit(main())
