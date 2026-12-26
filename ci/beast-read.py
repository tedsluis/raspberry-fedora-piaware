#!/usr/bin/env python3
"""Read a Beast output port and count the Mode S long frames that arrive.

Usage: beast-read.py <host> <port> <seconds>
Prints "<frames> <frames with the MLAT timestamp>". Exits 1 when the port
cannot be reached.
"""

import socket
import sys
import time

MLAT_TIMESTAMP = b"\xff\x00MLAT"


def main() -> int:
    host, port, seconds = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    data = bytearray()
    deadline = time.monotonic() + seconds
    with socket.create_connection((host, port), timeout=10) as connection:
        connection.settimeout(1)
        while time.monotonic() < deadline:
            try:
                chunk = connection.recv(65536)
            except socket.timeout:
                continue
            if not chunk:
                break
            data += chunk

    # A frame starts with 0x1a and a type; a 0x1a inside a frame is doubled.
    frames = mlat = 0
    position = 0
    while position < len(data) - 1:
        if data[position] != 0x1A:
            position += 1
            continue
        if data[position + 1] == 0x1A:
            position += 2
            continue
        if data[position + 1] == ord("3"):
            body = bytes(data[position + 2 : position + 40]).replace(b"\x1a\x1a", b"\x1a")
            if len(body) >= 21:
                frames += 1
                if body[:6] == MLAT_TIMESTAMP:
                    mlat += 1
        position += 2
    print(frames, mlat)
    return 0


if __name__ == "__main__":
    sys.exit(main())
