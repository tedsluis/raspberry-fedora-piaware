#!/usr/bin/env python3
"""Tests for ci/beast-read.py: only complete frames are counted."""

import importlib.util
import pathlib
import sys

PATH = pathlib.Path(__file__).resolve().parent / "beast-read.py"
spec = importlib.util.spec_from_file_location("beast_read", PATH)
beast = importlib.util.module_from_spec(spec)
spec.loader.exec_module(beast)

failed = False
MLAT = b"\xff\x00MLAT"
CLOCK = bytes([0, 0, 0, 1, 2, 3])


def expect(description: str, actual, wanted) -> None:
    global failed
    if actual == wanted:
        print(f"ok: {description}")
    else:
        print(f"FAILED: {description}: got {actual!r}, expected {wanted!r}")
        failed = True


def frame(kind: str, timestamp: bytes, message: bytes) -> bytes:
    body = timestamp + b"\x40" + message
    return b"\x1a" + kind.encode() + body.replace(b"\x1a", b"\x1a\x1a")


def main() -> int:
    long_message = bytes(range(0x80, 0x8E))
    plain = frame("3", CLOCK, long_message)
    mlat = frame("3", MLAT, long_message)
    short = frame("2", CLOCK, bytes(7))
    mode_ac = frame("1", CLOCK, bytes(2))

    expect("one long frame", beast.count(plain), (1, 0))
    expect("an MLAT frame", beast.count(plain + mlat + plain), (3, 1))
    expect("short and Mode A/C frames are not long frames", beast.count(short + mode_ac + plain), (1, 0))
    expect("their bodies are read whole", [kind for kind, _ in beast.frames(short + mode_ac + plain)], [0x32, 0x31, 0x33])

    escaped = frame("3", bytes([0x1A, 0, 0x1A, 0x1A, 0, 1]), bytes([0x1A] * 14))
    expect("a doubled 0x1a is one byte", beast.frames(escaped), [(0x33, bytes([0x1A, 0, 0x1A, 0x1A, 0, 1, 0x40] + [0x1A] * 14))])
    expect("an escaped frame next to an MLAT frame", beast.count(escaped + mlat), (2, 1))

    # A frame that is cut short must not borrow bytes of the next one.
    expect("a cut MLAT frame followed by a whole frame", beast.count(mlat[:12] + plain), (1, 0))
    expect("a frame cut by the end of the data", beast.count(plain + mlat[:-1]), (1, 0))
    expect("a frame cut after a single 0x1a", beast.count(plain + b"\x1a"), (1, 0))
    expect("a frame cut inside a doubled 0x1a", beast.count(escaped[:3]), (0, 0))

    other = b"\x1a\xe3" + bytes([1, 0x1A, 0x1A, 0x33, 4, 5, 6, 7, 8])
    expect("a frame of another type is skipped", beast.count(other + plain), (1, 0))
    expect("bytes before the first frame are skipped", beast.count(b"\x00\x33\x33" + plain), (1, 0))
    expect("no data", beast.count(b""), (0, 0))
    marked = frame("3", bytes([0x5A, 0x17, 0, 0, 0, 9]), long_message)
    expect("frames with a marked timestamp", beast.count(plain + marked + mlat, bytes.fromhex("5a17")), (3, 1, 1))
    every_split = {beast.count((plain + escaped + mlat)[:cut])[0] for cut in range(len(plain + escaped + mlat) + 1)}
    expect("cutting anywhere never counts more than the whole frames", every_split, {0, 1, 2, 3})
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
