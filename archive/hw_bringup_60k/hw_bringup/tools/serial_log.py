#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Capture the S1 bring-up telemetry into a timestamped log file.

Usage (use the project venv, it already has pyserial):
    E:\\26Embedded\\_work_60k\\venv\\Scripts\\python.exe serial_log.py ^
        --port COM20 --out ..\\logs\\pinwalk.log

Each received line is written twice-shaped:
    raw line as received  (so check_pinwalk.py can parse it strictly)
and the host receive time is kept in a parallel .tsv for latency bookkeeping.

The adapter must be a 3.3 V USB-TTL.  Wiring for this capture is RX-only:
    USB-TTL GND  <-> board GND (J8-3/4 or J9-3/4)
    USB-TTL RX   <-> board P19 (J9 pin 11)
Never connect the adapter's VCC to the board.
"""

import argparse
import datetime
import sys
import time

try:
    import serial
except ImportError:
    sys.exit("pyserial missing: use E:\\26Embedded\\_work_60k\\venv\\Scripts\\python.exe")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", required=True, help="e.g. COM20")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--out", required=True, help="path of the .log file")
    ap.add_argument("--seconds", type=float, default=0.0, help="0 = run until Ctrl-C")
    args = ap.parse_args()

    tsv_path = args.out + ".tsv"
    t0 = time.time()
    n = 0

    with serial.Serial(args.port, args.baud, timeout=0.2) as sp, \
            open(args.out, "w", encoding="utf-8", newline="\n") as log, \
            open(tsv_path, "w", encoding="utf-8", newline="\n") as tsv:
        tsv.write("host_time\telapsed_s\tline\n")
        print("listening on %s @ %d  -> %s" % (args.port, args.baud, args.out))
        buf = b""
        while True:
            if args.seconds and (time.time() - t0) > args.seconds:
                break
            chunk = sp.read(256)
            if chunk:
                buf += chunk
                while b"\n" in buf:
                    raw, buf = buf.split(b"\n", 1)
                    line = raw.decode("ascii", "replace").rstrip("\r")
                    log.write(line + "\n")
                    log.flush()
                    tsv.write("%s\t%.3f\t%s\n" % (
                        datetime.datetime.now().isoformat(timespec="milliseconds"),
                        time.time() - t0, line))
                    n += 1
                    print(line)
            else:
                # keep stdin responsive for Ctrl-C on Windows
                time.sleep(0.02)
        print("captured %d lines" % n)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\nstopped")
