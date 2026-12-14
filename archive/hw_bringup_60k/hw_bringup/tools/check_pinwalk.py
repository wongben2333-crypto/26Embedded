#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Validate an S1 pin-walk log and emit the measured pin map.

This is the acceptance gate for stage S1.  It checks the real artifact (the
serial log produced by the board), not a simulation.

Protocol expected from bringup_top.v (20 bytes per line):
    <K>=<4 hex state> @<10 hex ms>          K = 'S' periodic, 'E' on change

Checks
  1. every line matches the format exactly (length, radix, marker)
  2. timestamps are monotonic
  3. per-bit transition table: which bit changed, in which direction, when
  4. optional --require-all: every one of the 13 input bits must have shown both
     levels at least once (i.e. the operator walked the whole header)

Usage:
    python check_pinwalk.py --log ..\\logs\\pinwalk.log --require-all
Exit code 0 = PASS.
"""

import argparse
import re
import sys
from collections import OrderedDict

LINE_RE = re.compile(r"^([SE])=([0-9A-F]{4}) @([0-9A-F]{10})$")

# bit index -> (ball, header pin, note)
PINS = OrderedDict([
    (0,  ("AA19", "J8-5",  "")),
    (1,  ("AB20", "J8-6",  "")),
    (2,  ("AA20", "J8-7",  "")),
    (3,  ("AA21", "J8-8",  "")),
    (4,  ("AB21", "J8-9",  "")),
    (5,  ("AB22", "J8-10", "")),
    (6,  ("Y21",  "J8-11", "")),
    (7,  ("R18",  "J9-5",  "")),
    (8,  ("T18",  "J9-6",  "")),
    (9,  ("P16",  "J9-7",  "")),
    (10, ("R17",  "J9-8",  "")),
    (11, ("T21",  "J9-9",  "released by -use_cpu_as_gpio")),
    (12, ("R19",  "J9-12", "released by -use_cpu_as_gpio")),
])


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--log", required=True)
    ap.add_argument("--require-all", action="store_true",
                    help="fail unless every pin showed both levels")
    ap.add_argument("--map-out", default=None,
                    help="write the measured pin map as markdown")
    args = ap.parse_args()

    errors = []
    lines = 0
    first_ts = None
    last_ts = None
    prev_state = None
    seen = {b: set() for b in PINS}
    transitions = {b: [] for b in PINS}
    periodic = 0
    events = 0

    with open(args.log, "r", encoding="utf-8", errors="replace") as fh:
        for lineno, raw in enumerate(fh, 1):
            line = raw.rstrip("\r\n")
            if not line:
                continue
            m = LINE_RE.match(line)
            if not m:
                errors.append("line %d: malformed %r" % (lineno, line))
                continue
            kind, state_s, ts_s = m.groups()
            state = int(state_s, 16)
            ts = int(ts_s, 16)
            lines += 1
            if kind == "S":
                periodic += 1
            else:
                events += 1

            if first_ts is None:
                first_ts = ts
            elif ts < last_ts:
                errors.append("line %d: timestamp went backwards (%d -> %d)"
                              % (lineno, last_ts, ts))
            last_ts = ts

            if prev_state is None:
                for b in PINS:
                    seen[b].add((state >> b) & 1)
            else:
                diff = state ^ prev_state
                for b in PINS:
                    if diff >> b & 1:
                        transitions[b].append((ts, (state >> b) & 1))
            prev_state = state
            for b in PINS:
                seen[b].add((state >> b) & 1)

    print("lines=%d  periodic=%d  events=%d  span=%s ms"
          % (lines, periodic, events,
             (last_ts - first_ts) if first_ts is not None else "n/a"))

    if lines == 0:
        errors.append("no protocol lines found - check wiring / baud / TX pin")

    not_toggled = [b for b in PINS if len(seen[b]) < 2]
    if args.require_all:
        for b in not_toggled:
            ball, hdr, _ = PINS[b]
            errors.append("pin[%d] (%s, %s) never showed both levels" % (b, ball, hdr))

    print("\nbit  ball  hdr    transitions  last")
    for b in PINS:
        ball, hdr, note = PINS[b]
        tr = transitions[b]
        last = tr[-1][1] if tr else "-"
        print(" %2d  %-5s %-6s %11d  %s %s"
              % (b, ball, hdr, len(tr), last, ("(" + note + ")") if note else ""))

    if args.map_out:
        with open(args.map_out, "w", encoding="utf-8", newline="\n") as fh:
            fh.write("# S1 measured pin map\n\n")
            fh.write("log: `%s`  lines: %d  span: %s ms\n\n"
                     % (args.log, lines, (last_ts - first_ts) if first_ts is not None else "n/a"))
            fh.write("| bit | ball | header | transitions | toggled both levels |\n")
            fh.write("|----:|---|---|---:|---|\n")
            for b in PINS:
                ball, hdr, _ = PINS[b]
                fh.write("| %d | %s | %s | %d | %s |\n"
                         % (b, ball, hdr, len(transitions[b]),
                            "yes" if len(seen[b]) >= 2 else "NO"))
            fh.write("\n## transitions (ms, level)\n\n")
            for b in PINS:
                ball, hdr, _ = PINS[b]
                tr = ", ".join("%d:%d" % t for t in transitions[b][:20])
                fh.write("- pin[%d] %s %s: %s\n" % (b, ball, hdr, tr if tr else "(none)"))
        print("\npin map written to %s" % args.map_out)

    if errors:
        print("\nFAIL (%d problems)" % len(errors))
        for e in errors[:40]:
            print("  - " + e)
        return 1

    print("\nPASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
