#!/usr/bin/env python3
"""Fail if any tracked TOML file does not parse."""

import pathlib
import subprocess
import sys
import tomllib


def main() -> int:
    files = subprocess.run(
        ["git", "ls-files", "*.toml"], check=True, capture_output=True, text=True
    ).stdout.split()
    failed = False
    for name in files:
        try:
            tomllib.loads(pathlib.Path(name).read_text(encoding="utf-8"))
            print(f"ok: {name}")
        except tomllib.TOMLDecodeError as error:
            print(f"FAILED: {name}: {error}")
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
