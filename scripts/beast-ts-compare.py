#!/usr/bin/env python3
"""Compare the Beast timestamps of two receivers for the same ADS-B messages.

A Beast timestamp counts the sample clock of one receiver at 12 MHz. Two
receivers that hear the same aircraft give the same DF17/DF18 message two
timestamps; their difference A-B is an offset that drifts slowly (the two
oscillators differ some ppm). Samples that get lost between the stick and
the decoder make one counter fall behind for good: a step in A-B. That is
what an MLAT server calls an unstable clock. A decoder reports only the
samples it drops itself, not those that never arrived over USB.

  beast-ts-compare.py A B [--seconds N]      two receivers (resolution ~1 us)
  beast-ts-compare.py A   [--seconds N]      one receiver against the system
                                             clock (coarse, ~0.5 ms)

A and B are host:port of a Beast output, for example on the Pi
  beast-ts-compare.py 127.0.0.1:30015 127.0.0.1:30005 --seconds 900

Reading the result
  step, A fell behind   A lost samples (|step| samples at 12 MSPS)
  step, B fell behind   B lost samples (an RTL stick at 2.4 MSPS: |ticks|/5)
  no steps              both sample clocks ran without a gap
  same clock            A and B carry identical timestamps (a relay of the
                        same decoder): the path between them changes nothing

Every source also gets a rate against the system clock (runs of five
minutes and longer), from the first to the last seconds of the run: a stick
that keeps losing samples looks slow there, by the time it lost. That works
without a second receiver, so also with the other chain stopped or on
another computer. A healthy Airspy stays within a few ppm of a system clock
that chrony keeps on time.
--csv FILE writes A-B per second, for a plot.

Only reads; sends nothing to the ports. Standard library only, Python 3.8+.
Exit status: 0 no steps, 1 steps found, 2 no usable data.
"""

import argparse
import csv
import math
import queue
import socket
import statistics
import sys
import threading
import time
from collections import OrderedDict, deque

ESC = 0x1A
FREQ = 12_000_000  # Beast ticks per second
WRAP = 1 << 48
# Bytes of the message after timestamp (6) and signal (1), by frame type:
# Mode A/C, Mode S short, Mode S long, Radarcape status.
LENGTHS = {0x31: 2, 0x32: 7, 0x33: 14, 0x34: 14}
LONG = 0x33

PAIR_WINDOW = 2.0       # s: the same message reaches us from both sources within this
KEEP = 3.0              # s: how long an unmatched message waits for its twin
ACQ_MIN = 60            # candidates in one cluster before the offset is trusted
ACQ_WIDTH = 120_000     # ticks (10 ms): width of that cluster
TRACK_WIDTH = 240_000   # ticks (20 ms): a pair further from the current offset is not a pair
ENV_BIN = 5.0           # s: bin of the comparison with the system clock


class BeastParser:
    """Incremental Beast parser: feed() returns (type, body) per complete frame."""

    def __init__(self):
        self.buf = bytearray()
        self.truncated = 0

    def feed(self, data):
        buf = self.buf
        buf += data
        n = len(buf)
        out = []
        pos = 0
        while True:
            start = buf.find(ESC, pos)
            if start < 0:
                pos = n
                break
            if start + 1 >= n:
                pos = start
                break
            kind = buf[start + 1]
            if kind == ESC:          # a doubled 0x1a inside something we skip
                pos = start + 2
                continue
            length = LENGTHS.get(kind)
            if length is None:       # a frame type we do not know: skip it
                pos = start + 2
                continue
            need = 7 + length
            p = start + 2
            chunk = buf[p:p + need]
            if len(chunk) == need and ESC not in chunk:
                out.append((kind, bytes(chunk)))
                pos = p + need
                continue
            body = bytearray()
            state = 0                # 0 complete, 1 wait for more data, 2 cut short
            while len(body) < need:
                if p >= n:
                    state = 1
                    break
                b = buf[p]
                if b == ESC:
                    if p + 1 >= n:
                        state = 1
                        break
                    if buf[p + 1] != ESC:
                        state = 2    # the next frame starts here
                        break
                    p += 1
                body.append(b)
                p += 1
            if state == 1:
                pos = start
                break
            if state == 2:
                self.truncated += 1
                pos = p
                continue
            out.append((kind, bytes(body)))
            pos = p
        del buf[:pos]
        return out


class Source(threading.Thread):
    """Reads one Beast port; puts (name, t_mono, t_wall, ts, payload) of every
    DF17/DF18 frame on the queue and keeps per-source statistics."""

    def __init__(self, name, address, out, stop):
        super().__init__(daemon=True)
        self.name_ = name
        self.address = address
        host, _, port = address.rpartition(":")
        self.target = (host or "127.0.0.1", int(port))
        self.out = out
        self.stop = stop
        self.error = None
        self.frames = 0
        self.adsb = 0
        self.out_of_order = 0
        self.restarts = 0
        self.synthetic = 0
        self.last = None
        self.wraps = 0
        self.first_data = None
        self.last_data = None
        self.truncated = 0
        # comparison with the system clock: bin -> [min(t_mono - ts/FREQ), t_mono, t_wall]
        self.env = {}
        self.env_t0 = None

    def run(self):
        parser = BeastParser()
        try:
            sock = socket.create_connection(self.target, timeout=10)
        except OSError as exc:
            self.error = "cannot connect to %s: %s" % (self.address, exc)
            self.stop.set()
            return
        sock.settimeout(1.0)
        with sock:
            while not self.stop.is_set():
                try:
                    data = sock.recv(65536)
                except socket.timeout:
                    continue
                except OSError as exc:
                    self.error = "%s: %s" % (self.address, exc)
                    self.stop.set()
                    return
                if not data:
                    self.error = "%s closed the connection" % self.address
                    self.stop.set()
                    return
                t_mono = time.monotonic()
                t_wall = time.time()
                if self.first_data is None:
                    self.first_data = t_mono
                    self.env_t0 = t_mono
                self.last_data = t_mono
                batch = []
                for kind, body in parser.feed(data):
                    if kind not in (0x32, LONG):
                        continue
                    ts = int.from_bytes(body[:6], "big")
                    # zero: no timestamp; 0xFF....: synthetic (MLAT results and the like)
                    if ts == 0 or body[0] == 0xFF:
                        self.synthetic += 1
                        continue
                    self.frames += 1
                    last = self.last
                    if last is None or ts >= last:
                        self.last = ts
                    elif last - ts > WRAP // 2:      # the 48-bit counter wrapped
                        self.wraps += 1
                        self.last = ts
                    elif last - ts > 90 * FREQ:      # the decoder started again
                        self.restarts += 1
                        self.last = ts
                    else:
                        self.out_of_order += 1
                    ts_u = ts + self.wraps * WRAP
                    key = int((t_mono - self.env_t0) // ENV_BIN)
                    delay = t_mono - ts_u / FREQ
                    slot = self.env.get(key)
                    if slot is None:
                        self.env[key] = [delay, t_mono, t_wall]
                    elif delay < slot[0]:
                        slot[0] = delay
                        slot[1] = t_mono
                    if kind == LONG and (body[7] >> 3) in (17, 18):
                        self.adsb += 1
                        batch.append((self.name_, t_mono, t_wall, ts_u, body[7:]))
                if batch:
                    self.out.put(batch)
        self.truncated = parser.truncated


def median(values):
    return statistics.median(values)


def robust_sigma(values):
    if len(values) < 2:
        return 0.0
    mid = median(values)
    return 1.4826 * median([abs(v - mid) for v in values])


class Bins:
    """One-second bins of (x, y, t_wall) points, closed as x moves on."""

    def __init__(self):
        self.open = {}
        self.closed = []     # (x_median, y_median, n, t_wall, sigma_in_bin)
        self.newest = None

    def add(self, x, y, t_wall):
        key = math.floor(x)
        slot = self.open.get(key)
        if slot is None:
            self.open[key] = slot = ([], [], t_wall)
        slot[0].append(x)
        slot[1].append(y)
        if self.newest is None or key > self.newest:
            self.newest = key
            for old in sorted(k for k in self.open if k < key - 2):
                self._close(old)

    def _close(self, key):
        xs, ys, t_wall = self.open.pop(key)
        if len(xs) < 5:
            return
        order = sorted(range(len(xs)), key=xs.__getitem__)
        xs = [xs[i] for i in order]
        ys = [ys[i] for i in order]
        sigma = None
        if len(xs) >= 20:
            half = len(xs) // 2
            dx = median(xs[half:]) - median(xs[:half])
            slope = (median(ys[half:]) - median(ys[:half])) / dx if dx > 0 else 0.0
            x0, y0 = median(xs), median(ys)
            sigma = robust_sigma([y - y0 - slope * (x - x0) for x, y in zip(xs, ys)])
        self.closed.append((median(xs), median(ys), len(xs), t_wall, sigma))

    def flush(self):
        for key in sorted(self.open):
            self._close(key)
        self.closed.sort()


def find_steps(points, min_step, max_gap):
    """points: (x, y, label) sorted by x. Returns (slopes, steps, noise, threshold):
    the local trend between consecutive points and every step away from it,
    as (label, size); neighbouring steps are merged."""
    diffs = []
    for (x0, y0, _), (x1, y1, label) in zip(points, points[1:]):
        dx = x1 - x0
        if dx <= 0:
            continue
        diffs.append((dx, y1 - y0, label, dx <= max_gap))
    rates = [dy / dx for dx, dy, _, near in diffs if near]
    if not rates:
        return [], [], 0.0, min_step
    overall = median(rates)
    local = []
    for i in range(len(diffs)):
        window = [dy / dx for dx, dy, _, near in diffs[max(0, i - 30):i + 31] if near]
        local.append(median(window) if len(window) >= 5 else overall)
    residuals = [dy - rate * dx for (dx, dy, _, _), rate in zip(diffs, local)]
    noise = robust_sigma(residuals)
    threshold = max(min_step, 6 * noise)
    steps = []
    previous = False
    for (dx, dy, label, _), res in zip(diffs, residuals):
        if abs(res) > threshold:
            if previous:
                steps[-1] = (steps[-1][0], steps[-1][1] + res)
            else:
                steps.append((label, res))
            previous = True
        else:
            previous = False
    steps = [s for s in steps if abs(s[1]) > threshold]
    return local, steps, noise, threshold


def clock_text(t_wall):
    return time.strftime("%H:%M:%S", time.localtime(t_wall))


def analyse_system_clock(source, min_step):
    """Timestamps of one source against the system clock, from the smallest
    delay in every bin. Returns (ppm, steps, noise) or None."""
    keys = sorted(source.env)[1:-1]      # the first and last bin are partial
    if len(keys) < 6:
        return None
    points = [(source.env[k][1], source.env[k][0], source.env[k][2]) for k in keys]
    local, steps, noise, _ = find_steps(points, min_step, 3 * ENV_BIN)
    if not local:
        return None
    # The rate from the first to the last bins of the run, so that every lost
    # sample counts: losses show here as a clock that runs slow.
    rate = None
    if len(points) >= 12 and points[-3][0] - points[2][0] >= 120:
        lag = median([p[1] for p in points[-5:]]) - median([p[1] for p in points[:5]])
        span = points[-3][0] - points[2][0]
        rate = (-lag / span * 1e6, abs(lag) * 1e3, "behind" if lag >= 0 else "ahead", span)
    return rate, steps, noise


def report(sources, bins, stats, args, final):
    elapsed = max(1e-9, stats["elapsed"])
    closed = bins.closed
    points = [(x, y, t_wall) for x, y, _, t_wall, _ in closed]
    local, steps, noise, threshold = find_steps(points, args.min_step_us * FREQ / 1e6, 5.0)
    sigmas = [s for *_, s in closed if s is not None]
    jitter = median(sigmas) if sigmas else None

    if not final:
        if not local:
            print("%s  %6.0f s  pairs %d  (no trend yet)" % (
                clock_text(time.time()), elapsed, stats["pairs"]), flush=True)
        else:
            print("%s  %6.0f s  pairs %d  drift %+.2f ppm  steps so far: %d" % (
                clock_text(time.time()), elapsed, stats["pairs"],
                median(local) / FREQ * 1e6, len(steps)), flush=True)
        return len(steps)

    print()
    print("Sources (%.0f s)" % elapsed)
    system = {}
    for src in sources:
        span = max(1e-9, (src.last_data or 0) - (src.first_data or 0))
        result = analyse_system_clock(src, args.min_system_step_ms / 1e3)
        system[src.name_] = result
        if result and result[0] is not None:
            rate = "%+.1f ppm against the system clock (%.2f ms %s after %.0f s)" % result[0]
        else:
            rate = "run too short for a rate against the system clock"
        print("  %s %-24s %6.0f Mode S/s, %5.0f DF17+18/s, out of order %d, clock restarts %d, %s" % (
            src.name_, src.address, src.frames / span, src.adsb / span, src.out_of_order,
            src.restarts, rate))

    found = 0
    if len(sources) == 2:
        print("Pairs")
        print("  matched %d (%.1f/s), not a pair %d, offset searched %d time(s)" % (
            stats["pairs"], stats["pairs"] / elapsed, stats["rejected"], stats["locks"]))
        if stats["same"] > 0.5 * stats["pairs"] and abs(median(local or [0])) < 1:
            other = stats["pairs"] - stats["same"]
            print("Result: A and B carry the same clock. %d of %d pairs have identical "
                  "timestamps%s." % (stats["same"], stats["pairs"], "" if other == 0 else
                                     "; %d differ, by up to %.2f us" % (
                                         other, stats["maxdiff"] / FREQ * 1e6)))
            return 0 if other == 0 else 1
        if not local:
            print("Result: not enough matched messages for a trend. Do both sources hear "
                  "the same aircraft, and does each carry one clock?")
            return 2
        rates = [r / FREQ * 1e6 for r in local]
        print("  drift A-B %+.2f ppm (between %+.2f and %+.2f over the run)" % (
            median(rates), min(rates), max(rates)))
        if jitter is not None:
            print("  jitter of one pair around the trend: %.2f us" % (jitter / FREQ * 1e6))
        print("Steps in A-B above %.1f us: %d" % (threshold / FREQ * 1e6, len(steps)))
        for t_wall, size in steps:
            who = "A" if size < 0 else "B"
            print("  %s  %+12.2f us  %+10.0f ticks  %6.2f blocks  %s fell behind" % (
                clock_text(t_wall), size / FREQ * 1e6, size, abs(size) / args.block, who))
        behind_a = sum(1 for _, size in steps if size < 0)
        found = len(steps)
        if not steps:
            print("Result: no steps. Both sample clocks ran without a gap for %.0f s." % elapsed)
        else:
            print("Result: %d step(s): A fell behind %d time(s), B %d time(s). A counter that "
                  "falls behind lost samples before the decoder." % (
                      found, behind_a, found - behind_a))

    for src in sources:
        result = system[src.name_]
        if not result:
            continue
        _, env_steps, env_noise = result
        if len(sources) == 1 or env_steps:
            print("%s against the system clock (coarse, noise %.2f ms): %d step(s) above %.1f ms" % (
                src.name_, env_noise * 1e3, len(env_steps),
                max(args.min_system_step_ms, 6 * env_noise * 1e3)))
            for t_wall, size in env_steps[:40]:
                print("  about %s  %+8.2f ms  %6.2f blocks  %s" % (
                    clock_text(t_wall), size * 1e3, abs(size) * FREQ / args.block,
                    "timestamps fell behind" if size > 0 else "timestamps jumped ahead"))
        if len(sources) == 1:
            found = len(env_steps)
            if not env_steps:
                print("Result: no step above the noise. Losses smaller than that stay "
                      "invisible in this mode; compare with a second receiver for those.")
    return 1 if found else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("a", metavar="A", help="host:port of the first Beast output")
    ap.add_argument("b", metavar="B", nargs="?", help="host:port of the second Beast output")
    ap.add_argument("--seconds", type=float, default=300, help="how long to listen (default 300)")
    ap.add_argument("--min-step-us", type=float, default=2.0,
                    help="smallest step in A-B to report, microseconds (default 2.0)")
    ap.add_argument("--min-system-step-ms", type=float, default=0.5,
                    help="smallest step against the system clock, milliseconds (default 0.5)")
    ap.add_argument("--block", type=float, default=4096,
                    help="also show every step as a multiple of this many 12 MHz ticks "
                         "(default 4096: one USB block of an Airspy with bit packing at 12 MSPS; "
                         "8192 without packing)")
    ap.add_argument("--progress", type=float, default=60, help="seconds between progress lines")
    ap.add_argument("--csv", help="write the one-second bins of A-B to this file")
    args = ap.parse_args()

    stop = threading.Event()
    inbox = queue.Queue()
    sources = [Source("A", args.a, inbox, stop)]
    if args.b:
        sources.append(Source("B", args.b, inbox, stop))
    for src in sources:
        src.start()

    waiting = {"A": OrderedDict(), "B": OrderedDict()}
    other = {"A": "B", "B": "A"}
    bins = Bins()
    stats = {"pairs": 0, "rejected": 0, "locks": 0, "same": 0, "maxdiff": 0, "elapsed": 0.0}
    candidates = deque(maxlen=600)
    recent = deque(maxlen=31)
    level = None
    misses = 0
    last_hit = None
    x0 = None
    started = time.monotonic()
    next_progress = started + args.progress

    try:
        while not stop.is_set():
            now = time.monotonic()
            if now - started >= args.seconds:
                break
            if now >= next_progress:
                next_progress += args.progress
                stats["elapsed"] = now - started
                if len(sources) == 2:
                    report(sources, bins, stats, args, final=False)
                else:
                    print("%s  %6.0f s  %d Mode S frames" % (
                        clock_text(time.time()), now - started, sources[0].frames), flush=True)
            try:
                batch = inbox.get(timeout=0.5)
            except queue.Empty:
                continue
            if len(sources) < 2:
                continue
            for name, t_mono, t_wall, ts, payload in batch:
                mine, theirs = waiting[name], waiting[other[name]]
                while mine and t_mono - next(iter(mine.values()))[0] > KEEP:
                    mine.popitem(last=False)
                twin = theirs.pop(payload, None)
                if twin is None or abs(t_mono - twin[0]) > PAIR_WINDOW:
                    mine.pop(payload, None)
                    mine[payload] = (t_mono, ts)
                    continue
                ts_a, ts_b = (ts, twin[1]) if name == "A" else (twin[1], ts)
                delta = ts_a - ts_b
                if level is None:
                    candidates.append((delta, ts_b, t_wall, payload))
                    if len(candidates) < ACQ_MIN:
                        continue
                    ordered = sorted(c[0] for c in candidates)
                    best, lo = (0, 0), 0
                    for hi in range(len(ordered)):
                        while ordered[hi] - ordered[lo] > ACQ_WIDTH:
                            lo += 1
                        if hi - lo + 1 > best[0]:
                            best = (hi - lo + 1, lo)
                    count, lo = best
                    if count < ACQ_MIN or count < 0.5 * len(candidates):
                        continue
                    level = median(ordered[lo:lo + count])
                    stats["locks"] += 1
                    recent.clear()
                    replay = [c for c in candidates if abs(c[0] - level) <= ACQ_WIDTH]
                    candidates.clear()
                    misses = 0
                else:
                    replay = [(delta, ts_b, t_wall, payload)]
                for delta, ts_b, t_wall, payload in replay:
                    if abs(delta - level) > TRACK_WIDTH:
                        stats["rejected"] += 1
                        misses += 1
                        candidates.append((delta, ts_b, t_wall, payload))
                        # the offset moved further than a pair may: look for it again
                        if misses >= 20 and (last_hit is None or t_mono - last_hit > 5):
                            level = None
                            break
                        continue
                    misses = 0
                    last_hit = t_mono
                    recent.append(delta)
                    level = median(recent)
                    if x0 is None:
                        x0 = ts_b
                    stats["pairs"] += 1
                    if delta == 0:
                        stats["same"] += 1
                    elif abs(delta) > stats["maxdiff"]:
                        stats["maxdiff"] = abs(delta)
                    bins.add((ts_b - x0) / FREQ, delta, t_wall)
    except KeyboardInterrupt:
        print("interrupted", file=sys.stderr)
    stop.set()
    for src in sources:
        src.join(timeout=3)
    stats["elapsed"] = time.monotonic() - started
    for src in sources:
        if src.error:
            print("ERROR: " + src.error, file=sys.stderr)
    bins.flush()
    if args.csv and bins.closed:
        with open(args.csv, "w", newline="") as handle:
            out = csv.writer(handle)
            out.writerow(["time", "seconds_b", "a_minus_b_ticks", "pairs", "sigma_ticks"])
            for x, y, n, t_wall, sigma in bins.closed:
                out.writerow([clock_text(t_wall), "%.3f" % x, "%.1f" % y, n,
                              "" if sigma is None else "%.2f" % sigma])
    if not any(src.frames for src in sources):
        print("Result: no Mode S frames received.")
        return 2
    return report(sources, bins, stats, args, final=True)


if __name__ == "__main__":
    sys.exit(main())
