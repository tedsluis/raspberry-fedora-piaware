#!/usr/bin/env python3
"""Compare what two or more receivers hear at the same moment.

Message counts say little: a receiver that hears the same aircraft more often
has more messages but no better coverage. This script counts position slots
instead. Every ten seconds it reads data/aircraft.json of every receiver, and
for every aircraft it notes which receivers had a position of the last ten
seconds. Such an (aircraft, ten seconds) pair is one slot. The share of slots
that only one receiver has is what that receiver adds to the others.

Only polls in which every receiver answered with new data are counted. When
one receiver does not answer, or answers with the data of the poll before,
the whole poll is rejected: otherwise everything the other receiver heard
would count as heard by it alone. Only positions the receiver decoded itself
from ADS-B count; MLAT, ADS-R and TIS-B positions were relayed by others.

It only reads over HTTP and changes nothing on the receivers.

Record, for as long as it runs (stop with Ctrl-C):

    scripts/coverage-compare.py record rx1=http://<pi>:8080 rx2=http://<pi>:8082

Report on everything recorded, on the given days, or on hours of a day
(from the first hour up to, not including, the second):

    scripts/coverage-compare.py report
    scripts/coverage-compare.py report 2026-12-30 2026-12-31
    scripts/coverage-compare.py report 2026-12-30/12-15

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


def sector(direction) -> str:
    if not isinstance(direction, (int, float)):
        return "unknown"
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
        self.polls = 0  # polls that were counted
        self.rejected = 0  # polls that were not: a receiver failed or was stale
        self.failed = collections.Counter()
        self.stale = collections.Counter()
        # (receivers with a position, distance, sector, altitude) -> slots
        self.slots = collections.Counter()
        # aircraft -> receivers that heard anything of it, or had a position
        self.heard = collections.defaultdict(set)
        self.positions = collections.defaultdict(set)
        self.max_km = collections.Counter()
        self.messages = collections.Counter()
        self.restarts = collections.Counter()

    def add(self, data: dict[str, dict | None], previous: dict[str, dict]) -> None:
        """Count one poll. `previous` holds, per receiver, "now" and "messages"
        of its last answer; it is kept between hours and updated here."""
        usable = True
        for name in self.receivers:
            reply = data.get(name)
            if not isinstance(reply, dict) or not isinstance(reply.get("now"), (int, float)):
                self.failed[name] += 1
                usable = False
                continue
            last = previous.get(name)
            if last is not None and reply["now"] <= last["now"]:
                self.stale[name] += 1
                usable = False
                continue
            count = reply.get("messages")
            if isinstance(count, int) and not isinstance(count, bool):
                if last is not None and last["messages"] is not None:
                    if count >= last["messages"]:
                        self.messages[name] += count - last["messages"]
                    else:
                        self.restarts[name] += 1  # the counter started again
            else:
                count = None
            previous[name] = {"now": reply["now"], "messages": count}
        if not usable:
            self.rejected += 1
            return
        self.polls += 1
        fresh = collections.defaultdict(dict)  # aircraft -> receiver -> record
        for name in self.receivers:
            for aircraft in data[name].get("aircraft", []):
                code = aircraft.get("hex")
                if not code or code.startswith("~"):
                    continue  # no ICAO address: cannot be matched between receivers
                if aircraft.get("seen", 999) < INTERVAL:
                    self.heard[code].add(name)
                if aircraft.get("seen_pos", 999) < INTERVAL and isinstance(aircraft.get("r_dst"), (int, float)):
                    # Only what this receiver decoded itself: not MLAT, and
                    # not ADS-R or TIS-B, which a ground station relays.
                    if str(aircraft.get("type", "")).startswith("adsb"):
                        fresh[code][name] = aircraft
        for code, by_receiver in fresh.items():
            combination = "+".join(name for name in self.receivers if name in by_receiver)
            # The class of a slot comes from the first receiver that has it.
            record = next(by_receiver[name] for name in self.receivers if name in by_receiver)
            km = record["r_dst"] * NMI_KM
            self.slots[
                (combination, distance_class(km), sector(record.get("r_dir")), altitude_class(record.get("alt_baro")))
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
            "rejected": self.rejected,
            "failed": dict(self.failed),
            "stale": dict(self.stale),
            "restarts": dict(self.restarts),
            "aircraft_heard": combinations(self.heard),
            "aircraft_with_position": combinations(self.positions),
            "max_km": dict(self.max_km),
            "messages": dict(self.messages),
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
    previous: dict[str, dict] = {}
    started = datetime.datetime.now()
    next_poll = time.monotonic()
    print(f"Recording {', '.join(names)} every {INTERVAL} seconds; Ctrl-C stops.")

    def flush() -> None:
        if hour.polls or hour.rejected:
            path = OUTPUT / f"{started.date().isoformat()}.jsonl"
            with path.open("a", encoding="utf-8") as output:
                output.write(json.dumps(hour.to_json(started)) + "\n")
            print(
                f"{started:%Y-%m-%d %H:%M} {hour.polls} polls written to {path.name}, "
                f"{hour.rejected} rejected"
            )

    try:
        while True:
            hour.add({name: fetch(url) for name, url in receivers.items()}, previous)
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


def selection(arguments: list[str]) -> dict[str, range] | None:
    """Days to report, each with its hours: "<date>" or "<date>/<from>-<to>"."""
    days: dict[str, range] = {}
    for argument in arguments:
        day, _, span = argument.partition("/")
        try:
            datetime.date.fromisoformat(day)
            first, last = (int(part) for part in span.split("-")) if span else (0, 24)
        except ValueError:
            return None
        if not 0 <= first < last <= 24:
            return None
        days[day] = range(first, last)
    return days


def selected(hour: dict, days: dict[str, range]) -> bool:
    started = datetime.datetime.fromisoformat(hour["hour"])
    return not days or started.hour in days.get(started.date().isoformat(), range(0))


def report(arguments: list[str]) -> int:
    days = selection(arguments)
    if days is None:
        print("Give days as <date> or <date>/<from>-<to>, for example 2026-12-30/12-15.", file=sys.stderr)
        return 2
    files = sorted(OUTPUT.glob("*.jsonl"))
    hours = [json.loads(line) for path in files for line in path.read_text(encoding="utf-8").splitlines()]
    hours = [hour for hour in hours if selected(hour, days)]
    if not hours:
        print("Nothing recorded yet.", file=sys.stderr)
        return 1
    names = hours[-1]["receivers"]
    hours = [hour for hour in hours if hour["receivers"] == names]
    polls = sum(hour["polls"] for hour in hours)
    rejected = sum(hour.get("rejected", 0) for hour in hours)
    print(f"{len(hours)} hours, {polls} polls, from {hours[0]['hour']} to {hours[-1]['hour']}")
    print(f"  {rejected} polls rejected because a receiver did not answer or had no new data")
    # Hours recorded before 2027-01-02 have no "rejected": there a failed poll
    # of one receiver was counted as slots of the other alone.
    old = sum(1 for hour in hours if "rejected" not in hour and any(hour["failed"].values()))
    if old:
        print(f"  {old} hours of an older recording counted polls in which a receiver failed")
    for name in names:
        failed = sum(hour["failed"].get(name, 0) for hour in hours)
        stale = sum(hour.get("stale", {}).get(name, 0) for hour in hours)
        restarts = sum(hour.get("restarts", {}).get(name, 0) for hour in hours)
        messages = sum(hour["messages"].get(name, 0) for hour in hours)
        furthest = max(hour["max_km"].get(name, 0) for hour in hours)
        print(
            f"  {name}: {messages} messages, furthest position {furthest} km, "
            f"{failed} failed polls, {stale} stale, {restarts} restarts of the counter"
        )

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
