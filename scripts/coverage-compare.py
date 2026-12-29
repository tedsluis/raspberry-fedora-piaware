#!/usr/bin/env python3
"""Compare what two or more receivers hear at the same moment.

Message counts say little: a receiver that hears the same aircraft more often
has more messages but no better coverage. This script counts position slots
instead. Every ten seconds it reads data/aircraft.json of every receiver, and
for every aircraft it notes which receivers had a position of the last ten
seconds. Such an (aircraft, ten seconds) pair is one slot. The share of slots
that only one receiver has is what that receiver adds to the others.

It only reads over HTTP and changes nothing on the receivers.

Record, for as long as it runs (stop with Ctrl-C):

    scripts/coverage-compare.py record rx1=http://<pi>:8080 rx2=http://<pi>:8082

Report on everything recorded, or on the given days:

    scripts/coverage-compare.py report
    scripts/coverage-compare.py report 2026-12-30 2026-12-31

The counts are written once an hour to local/coverage/<date>.jsonl, which
is not in git.
"""

import collections
import datetime
import json
import pathlib
import sys
import time
import urllib.request

OUTPUT = pathlib.Path(__file__).resolve().parent.parent / "local" / "coverage"
INTERVAL = 10  # seconds between polls, and the maximum age of a position
NMI_KM = 1.852  # readsb gives r_dst in nautical miles
DISTANCES = [25, 50, 100, 200, 300]  # upper limits in km; the last class is open
ALTITUDES = [3000, 10000, 30000]  # upper limits in feet; the last class is open
SECTOR = 30  # degrees


def distance_class(km: float) -> str:
    lower = 0
    for limit in DISTANCES:
        if km < limit:
            return f"{lower}-{limit} km"
        lower = limit
    return f">{lower} km"


def altitude_class(altitude) -> str:
    if altitude == "ground":
        return "ground"
    if not isinstance(altitude, (int, float)):
        return "unknown"
    lower = 0
    for limit in ALTITUDES:
        if altitude < limit:
            return f"{lower}-{limit} ft"
        lower = limit
    return f">{lower} ft"


def sector(direction: float) -> str:
    start = int(direction // SECTOR) * SECTOR % 360
    return f"{start:03d}-{start + SECTOR:03d}"


def fetch(url: str) -> dict | None:
    try:
        with urllib.request.urlopen(url.rstrip("/") + "/data/aircraft.json", timeout=5) as reply:
            return json.load(reply)
    except (OSError, ValueError):
        return None


class Hour:
    """Counts of one hour."""

    def __init__(self, receivers: list[str]) -> None:
        self.receivers = receivers
        self.polls = 0
        self.failed = collections.Counter()
        # (receivers with a position, distance, sector, altitude) -> slots
        self.slots = collections.Counter()
        # aircraft -> receivers that heard anything of it, or had a position
        self.heard = collections.defaultdict(set)
        self.positions = collections.defaultdict(set)
        self.max_km = collections.Counter()
        self.messages_start: dict[str, int] = {}
        self.messages_end: dict[str, int] = {}

    def add(self, data: dict[str, dict | None]) -> None:
        self.polls += 1
        fresh = collections.defaultdict(dict)  # aircraft -> receiver -> record
        for name, reply in data.items():
            if reply is None:
                self.failed[name] += 1
                continue
            self.messages_start.setdefault(name, reply.get("messages", 0))
            self.messages_end[name] = reply.get("messages", 0)
            for aircraft in reply.get("aircraft", []):
                code = aircraft.get("hex")
                if not code or code.startswith("~"):
                    continue  # no ICAO address: cannot be matched between receivers
                if aircraft.get("seen", 999) < INTERVAL:
                    self.heard[code].add(name)
                if aircraft.get("seen_pos", 999) < INTERVAL and "r_dst" in aircraft:
                    # MLAT and other relayed positions were not received here.
                    if str(aircraft.get("type", "")).startswith(("adsb", "adsr", "tisb")):
                        fresh[code][name] = aircraft
        for code, by_receiver in fresh.items():
            combination = "+".join(name for name in self.receivers if name in by_receiver)
            record = next(iter(by_receiver.values()))
            km = record["r_dst"] * NMI_KM
            self.slots[
                (combination, distance_class(km), sector(record.get("r_dir", 0)), altitude_class(record.get("alt_baro")))
            ] += 1
            for name, own in by_receiver.items():
                self.positions[code].add(name)
                self.max_km[name] = max(self.max_km[name], round(own["r_dst"] * NMI_KM))

    def to_json(self, started: datetime.datetime) -> dict:
        def combinations(seen: dict) -> dict:
            counts = collections.Counter(
                "+".join(name for name in self.receivers if name in names) for names in seen.values()
            )
            return dict(counts)

        return {
            "hour": started.isoformat(timespec="seconds"),
            "receivers": self.receivers,
            "polls": self.polls,
            "failed": dict(self.failed),
            "aircraft_heard": combinations(self.heard),
            "aircraft_with_position": combinations(self.positions),
            "max_km": dict(self.max_km),
            "messages": {
                name: self.messages_end[name] - self.messages_start[name]
                for name in self.messages_end
                if self.messages_end[name] >= self.messages_start[name]
            },
            "slots": [[*key, count] for key, count in sorted(self.slots.items())],
        }


def record(arguments: list[str], flush_seconds: int = 3600) -> int:
    receivers = dict(argument.split("=", 1) for argument in arguments)
    if len(receivers) < 2:
        print("Give at least two receivers as name=url.", file=sys.stderr)
        return 2
    names = list(receivers)
    OUTPUT.mkdir(parents=True, exist_ok=True)
    hour = Hour(names)
    started = datetime.datetime.now()
    next_poll = time.monotonic()
    print(f"Recording {', '.join(names)} every {INTERVAL} seconds; Ctrl-C stops.")

    def flush() -> None:
        if hour.polls:
            path = OUTPUT / f"{started.date().isoformat()}.jsonl"
            with path.open("a", encoding="utf-8") as output:
                output.write(json.dumps(hour.to_json(started)) + "\n")
            print(f"{started:%Y-%m-%d %H:%M} {hour.polls} polls written to {path.name}")

    try:
        while True:
            hour.add({name: fetch(url) for name, url in receivers.items()})
            now = datetime.datetime.now()
            if (now - started).total_seconds() >= flush_seconds or now.hour != started.hour:
                flush()
                hour, started = Hour(names), now
            next_poll += INTERVAL
            time.sleep(max(0.0, next_poll - time.monotonic()))
    except KeyboardInterrupt:
        flush()
    return 0


def table(title: str, rows: dict[str, collections.Counter], names: list[str]) -> None:
    """Per class: slots of the union, share per receiver, share only one has."""
    print(f"\n{title}")
    header = f"{'':<14}{'slots':>9}" + "".join(f"{name:>9}" for name in names)
    header += "".join(f"{'only ' + name:>12}" for name in names)
    print(header)
    for label, counts in rows.items():
        total = sum(counts.values())
        if not total:
            continue
        line = f"{label:<14}{total:>9}"
        for name in names:
            has = sum(count for combination, count in counts.items() if name in combination.split("+"))
            line += f"{100 * has / total:>8.1f}%"
        for name in names:
            line += f"{100 * counts.get(name, 0) / total:>11.1f}%"
        print(line)


def report(days: list[str]) -> int:
    files = sorted(OUTPUT.glob("*.jsonl"))
    if days:
        files = [path for path in files if path.stem in days]
    hours = [json.loads(line) for path in files for line in path.read_text(encoding="utf-8").splitlines()]
    if not hours:
        print("Nothing recorded yet.", file=sys.stderr)
        return 1
    names = hours[-1]["receivers"]
    hours = [hour for hour in hours if hour["receivers"] == names]
    polls = sum(hour["polls"] for hour in hours)
    print(f"{len(hours)} hours, {polls} polls, from {hours[0]['hour']} to {hours[-1]['hour']}")
    for name in names:
        failed = sum(hour["failed"].get(name, 0) for hour in hours)
        messages = sum(hour["messages"].get(name, 0) for hour in hours)
        furthest = max(hour["max_km"].get(name, 0) for hour in hours)
        print(f"  {name}: {messages} messages, furthest position {furthest} km, {failed} failed polls")

    for key, title in (("aircraft_heard", "heard"), ("aircraft_with_position", "with a position")):
        counts = collections.Counter()
        for hour in hours:
            counts.update(hour[key])
        total = sum(counts.values())
        print(f"\nAircraft per hour {title}, summed over the hours ({total}):")
        for combination, count in sorted(counts.items(), key=lambda item: -item[1]):
            print(f"  {combination:<20}{count:>8}{100 * count / total:>7.1f}%")

    overall = {"all": collections.Counter()}
    by_distance = collections.defaultdict(collections.Counter)
    by_sector = collections.defaultdict(collections.Counter)
    by_altitude = collections.defaultdict(collections.Counter)
    for hour in hours:
        for combination, distance, direction, altitude, count in hour["slots"]:
            overall["all"][combination] += count
            by_distance[distance][combination] += count
            by_sector[direction][combination] += count
            by_altitude[altitude][combination] += count
    distance_order = [distance_class(limit - 1) for limit in DISTANCES] + [distance_class(DISTANCES[-1])]
    altitude_order = ["ground"] + [altitude_class(limit - 1) for limit in ALTITUDES] + [altitude_class(ALTITUDES[-1]), "unknown"]
    table("Position slots (aircraft x ten seconds), own reception only", overall, names)
    table("By distance", {key: by_distance[key] for key in distance_order}, names)
    table("By altitude", {key: by_altitude[key] for key in altitude_order}, names)
    table("By direction (degrees)", dict(sorted(by_sector.items())), names)
    return 0


def main() -> int:
    if len(sys.argv) >= 2 and sys.argv[1] == "record":
        return record(sys.argv[2:])
    if len(sys.argv) >= 2 and sys.argv[1] == "report":
        return report(sys.argv[2:])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
