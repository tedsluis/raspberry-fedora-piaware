#!/usr/bin/env python3
"""Send valid ADS-B frames in Beast binary format to a readsb Beast input port.

Usage: beast-inject.py <host> <port> <seconds> [mlat]
With "mlat" every frame carries the timestamp that marks an MLAT result.
"""

import socket
import sys
import time

# Well-known DF17 extended squitter test frames with a valid CRC.
FRAMES = [
    "8D4840D6202CC371C32CE0576098",  # identification
    "8D40621D58C382D690C8AC2863A7",  # airborne position (even)
    "8D40621D58C386435CC412692AD6",  # airborne position (odd)
    "8D485020994409940838175B284F",  # airborne velocity
]


# readsb and dump1090 treat a frame with this timestamp as an MLAT result.
MLAT_TIMESTAMP = int.from_bytes(b"\xff\x00MLAT", "big")


def beast_frame(message_hex: str, timestamp: int) -> bytes:
    """Wrap one Mode S long message in a Beast type '3' frame."""
    payload = timestamp.to_bytes(6, "big") + bytes([0x80]) + bytes.fromhex(message_hex)
    return b"\x1a3" + payload.replace(b"\x1a", b"\x1a\x1a")


def main() -> int:
    host, port, seconds = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    mlat = len(sys.argv) > 4 and sys.argv[4] == "mlat"
    timestamp = 1
    deadline = time.monotonic() + seconds
    with socket.create_connection((host, port), timeout=10) as connection:
        while time.monotonic() < deadline:
            for frame in FRAMES:
                timestamp += 12_000_000
                stamp = MLAT_TIMESTAMP if mlat else timestamp
                connection.sendall(beast_frame(frame, stamp))
            time.sleep(0.5)
    return 0


if __name__ == "__main__":
    sys.exit(main())
