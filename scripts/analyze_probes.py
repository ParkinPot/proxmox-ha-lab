#!/usr/bin/env python3
"""Turn probe logs into downtime figures.

    analyze_probes.py trial.csv [inject_ms]
        -> downtime_ms,longest_ms,failed,windows,pre_failed,total,interval_ms
    analyze_probes.py --summary summary.csv -> per-mode trials, median, min, max
"""
import csv
import statistics
import sys
from collections import defaultdict


def outages(probes):
    """Duration of every outage: last success before it to first success after it."""
    found, start = [], None
    for i, (stamp, code) in enumerate(probes):
        if code != "200" and start is None:
            start = probes[i - 1][0]
        elif code == "200" and start is not None:
            found.append(stamp - start)
            start = None
    return found


def analyze(probes, inject_ms=None):
    """probes: [(timestamp_ms, http_code)].

    Downtime is measured from the last success before the first failure to the
    first success after it. longest_ms is the longest such outage, and pre_failed
    counts failures that started before the fault was injected (noise). Raises
    ValueError if the run cannot support that: no success before the failure, or
    no recovery.
    """
    probes = sorted(probes)
    ok = [code == "200" for _, code in probes]
    if not probes:
        raise ValueError("no probes")

    gaps = [b[0] - a[0] for a, b in zip(probes, probes[1:])]
    result = {
        "downtime_ms": 0,
        "longest_ms": 0,
        "failed": ok.count(False),
        "windows": sum(1 for i, good in enumerate(ok) if not good and (i == 0 or ok[i - 1])),
        "pre_failed": sum(
            1 for stamp, code in probes if inject_ms is not None and stamp < inject_ms and code != "200"
        ),
        "total": len(probes),
        "interval_ms": round(statistics.median(gaps)) if gaps else 0,
    }
    if all(ok):
        return result

    first_fail = ok.index(False)
    if first_fail == 0:
        raise ValueError("first probe failed: the service was not healthy before injection")
    recovery = next((i for i in range(first_fail, len(ok)) if ok[i]), None)
    if recovery is None:
        raise ValueError("service did not recover within the probe window")
    if not ok[-1]:
        raise ValueError("service was down again when the probe window ended")
    found = outages(probes)
    result["downtime_ms"] = found[0]
    result["longest_ms"] = max(found)
    return result


def summarize(rows):
    """rows: dicts from failover-summary.csv -> {mode: stats}."""
    by_mode = defaultdict(list)
    for row in rows:
        by_mode[row["mode"]].append(row)
    out = {}
    for mode, items in by_mode.items():
        down = [int(r["downtime_ms"]) for r in items]
        longest = [int(r["longest_ms"]) for r in items]
        out[mode] = {
            "trials": len(down),
            "median_ms": statistics.median(down),
            "min_ms": min(down),
            "max_ms": max(down),
            "longest_median_ms": statistics.median(longest),
            "longest_max_ms": max(longest),
            "pre_failed_total": sum(int(r["pre_failed"]) for r in items),
            "failed_probes_max": max(int(r["failed_probes"]) for r in items),
        }
    return out


def main(argv):
    if len(argv) == 2 and argv[0] == "--summary":
        with open(argv[1], newline="") as fh:
            for mode, s in summarize(csv.DictReader(fh)).items():
                print(mode, " ".join(f"{k}={v}" for k, v in s.items()))
        return 0
    if len(argv) not in (1, 2):
        print(__doc__, file=sys.stderr)
        return 2
    with open(argv[0], newline="") as fh:
        probes = [(int(r["timestamp_ms"]), r["http_code"]) for r in csv.DictReader(fh)]
    try:
        r = analyze(probes, int(argv[1]) if len(argv) == 2 else None)
    except ValueError as err:
        print(f"{argv[0]}: {err}", file=sys.stderr)
        return 1
    keys = ("downtime_ms", "longest_ms", "failed", "windows", "pre_failed", "total", "interval_ms")
    print(",".join(str(r[k]) for k in keys))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
