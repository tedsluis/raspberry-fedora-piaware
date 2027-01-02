#!/usr/bin/env python3
"""Tests for scripts/coverage-compare.py: which polls and positions count."""

import importlib.util
import pathlib
import sys

PATH = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "coverage-compare.py"
spec = importlib.util.spec_from_file_location("coverage_compare", PATH)
coverage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(coverage)

failed = False


def expect(description: str, actual, wanted) -> None:
    global failed
    if actual == wanted:
        print(f"ok: {description}")
    else:
        print(f"FAILED: {description}: got {actual!r}, expected {wanted!r}")
        failed = True


def aircraft(code: str, kind: str = "adsb_icao", **more) -> dict:
    return {"hex": code, "type": kind, "seen": 1, "seen_pos": 1, "r_dst": 10, "r_dir": 45, "alt_baro": 5000} | more


def reply(now: float, messages: int, *planes: dict) -> dict:
    return {"now": now, "messages": messages, "aircraft": list(planes)}


def slots(hour) -> dict:
    result: dict[str, int] = {}
    for (combination, *_), count in hour.slots.items():
        result[combination] = result.get(combination, 0) + count
    return result


def main() -> int:
    names = ["rx1", "rx2"]

    hour, previous = coverage.Hour(names), {}
    hour.add({"rx1": reply(10, 100, aircraft("aaaaaa")), "rx2": reply(10, 100, aircraft("aaaaaa"), aircraft("bbbbbb"))}, previous)
    expect("a poll with both receivers counts", (hour.polls, hour.rejected), (1, 0))
    expect("slots per combination", slots(hour), {"rx1+rx2": 1, "rx2": 1})

    # One receiver does not answer: nothing of this poll may count.
    hour.add({"rx1": None, "rx2": reply(20, 150, aircraft("aaaaaa"), aircraft("cccccc"))}, previous)
    expect("a poll with a failed receiver is rejected", (hour.polls, hour.rejected, hour.failed["rx1"]), (1, 1, 1))
    expect("and adds no slots", slots(hour), {"rx1+rx2": 1, "rx2": 1})
    expect("nor aircraft", "cccccc" in hour.heard, False)

    # A receiver answers with the data of before: stale.
    hour.add({"rx1": reply(10, 100, aircraft("aaaaaa")), "rx2": reply(30, 200, aircraft("aaaaaa"))}, previous)
    expect("a poll with a stale receiver is rejected", (hour.polls, hour.rejected, hour.stale["rx1"]), (1, 2, 1))
    hour.add({"rx1": "nonsense", "rx2": {"messages": 1}}, previous)
    expect("a malformed answer is a failed poll", (hour.failed["rx1"], hour.failed["rx2"], hour.rejected), (2, 1, 3))

    # Only own ADS-B reception counts; relayed and stale positions do not.
    hour, previous = coverage.Hour(names), {}
    hour.add(
        {
            "rx1": reply(10, 0, aircraft("aaaaaa", "adsr_icao"), aircraft("bbbbbb", "tisb_icao"), aircraft("cccccc", "mlat")),
            "rx2": reply(10, 0, aircraft("dddddd", "adsb_icao_nt"), aircraft("eeeeee", seen_pos=60), aircraft("~ffff1")),
        },
        previous,
    )
    expect("only own ADS-B positions are slots", slots(hour), {"rx2": 1})

    # The class of a shared slot does not depend on the order of the answers.
    one, two = coverage.Hour(names), coverage.Hour(names)
    near, far = aircraft("aaaaaa", r_dst=13.4), aircraft("aaaaaa", r_dst=13.6)  # 24.8 and 25.2 km
    one.add({"rx1": reply(10, 0, near), "rx2": reply(10, 0, far)}, {})
    two.add({"rx2": reply(10, 0, far), "rx1": reply(10, 0, near)}, {})
    expect("the order of the answers does not change the class", one.slots, two.slots)
    hour = coverage.Hour(names)
    hour.add({"rx1": reply(10, 0, aircraft("aaaaaa", r_dir=None)), "rx2": reply(10, 0)}, {})
    expect("an unknown direction is not north", [key[2] for key in hour.slots], ["unknown"])

    # Messages add up over the polls; a counter that starts again is noted.
    hour, previous = coverage.Hour(names), {}
    for now, first, second in ((10, 100, 100), (20, 150, 180), (30, 20, 260), (40, 70, 300)):
        hour.add({"rx1": reply(now, first), "rx2": reply(now, second)}, previous)
    expect("messages skip a restart of the counter", dict(hour.messages), {"rx1": 100, "rx2": 200})
    expect("the restart is counted", dict(hour.restarts), {"rx1": 1})
    following = coverage.Hour(names)
    following.add({"rx1": reply(50, 90), "rx2": reply(50, 310)}, previous)
    expect("the next hour continues from the last poll", dict(following.messages), {"rx1": 20, "rx2": 10})

    expect("a day selects all its hours", coverage.selection(["2026-12-30"]), {"2026-12-30": range(0, 24)})
    days = coverage.selection(["2026-12-30/12-15"])
    expect("hours of a day", days, {"2026-12-30": range(12, 15)})
    expect("an hour inside the selection", coverage.selected({"hour": "2026-12-30T14:00:03"}, days), True)
    expect("an hour outside the selection", coverage.selected({"hour": "2026-12-30T15:00:03"}, days), False)
    expect("another day", coverage.selected({"hour": "2026-12-31T13:00:03"}, days), False)
    expect("a wrong selection", coverage.selection(["2026-12-30/15-12"]), None)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
