#!/usr/bin/env python3
"""Stand in for a decoder such as airspy_adsb: offer Beast frames on a port.

Usage: beast-serve.py <port>
Every client that connects gets the test frames of beast-inject.py, twice a
second, until it disconnects. The timestamps start with the two bytes of
MARK and count up, so a reader further down the chain can tell whether the
frames still carry the timestamps of this source.
"""

import importlib.util
import pathlib
import socketserver
import sys
import time

MARK = 0x5A17  # first two bytes of every timestamp sent here

spec = importlib.util.spec_from_file_location("beast_inject", pathlib.Path(__file__).with_name("beast-inject.py"))
inject = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inject)


class Source(socketserver.BaseRequestHandler):
    def handle(self) -> None:
        count = 0
        try:
            while True:
                for frame in inject.FRAMES:
                    count += 1
                    timestamp = (MARK << 32) + (count * 12_000_000) % (1 << 32)
                    self.request.sendall(inject.beast_frame(frame, timestamp))
                time.sleep(0.5)
        except OSError:
            return  # the client went away


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main() -> int:
    with Server(("", int(sys.argv[1])), Source) as server:
        server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
