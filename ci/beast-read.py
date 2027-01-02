#!/usr/bin/env python3
"""Read a Beast output port and count the Mode S long frames that arrive.

Usage: beast-read.py <host> <port> <seconds>
Prints "<frames> <frames with the MLAT timestamp>". Exits 1 when the port
cannot be reached.
"""

import socket
import sys
import time

ESCAPE = 0x1A
MLAT_TIMESTAMP = b"\xff\x00MLAT"
# Bytes of the message after the type, by type: Mode A/C, Mode S short and
# Mode S long. Before it come six bytes of timestamp and one of signal level.
MESSAGE_LENGTH = {ord("1"): 2, ord("2"): 7, ord("3"): 14}
LONG = ord("3")


def frames(data: bytes) -> list[tuple[int, bytes]]:
    """Split a Beast stream into (type, body) of every complete frame.

    A frame is 0x1a, a type and a body of fixed length in which every 0x1a
    is doubled. A frame that is cut short, by the end of the data or by the
    start of the next frame, is left out, and so is a frame of another type.
    """
    found = []
    position = 0
    while position < len(data) - 1:
        if data[position] != ESCAPE:
            position += 1
            continue
        kind = data[position + 1]
        if kind == ESCAPE:
            position += 2  # a doubled 0x1a inside something that was skipped
            continue
        position += 2
        if kind not in MESSAGE_LENGTH:
            continue
        length = 7 + MESSAGE_LENGTH[kind]
        body = bytearray()
        while len(body) < length and position < len(data):
            if data[position] == ESCAPE:
                if position + 1 >= len(data) or data[position + 1] != ESCAPE:
                    break  # the next frame starts here, or the data ends
                position += 1
            body.append(data[position])
            position += 1
        if len(body) == length:
            found.append((kind, bytes(body)))
    return found


def count(data: bytes) -> tuple[int, int]:
    """Number of Mode S long frames, and how many have the MLAT timestamp."""
    long_frames = [body for kind, body in frames(data) if kind == LONG]
    return len(long_frames), sum(1 for body in long_frames if body[:6] == MLAT_TIMESTAMP)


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

    print(*count(bytes(data)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
