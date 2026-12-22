"""Summarize a `qshell replay` JSON-lines run.

Per shot (routes=1): service round trip, dispatch, queue and return cycles from
QShell's hardware counters, Helios's own decode cycle counter (bytes 1-2 of the
native response), and host round-trip time. Prints percentiles in ns (4 ns
shell cycles; Helios cycles reported raw).
"""

import json
import sys

import numpy as np


def pct(a):
    a = np.asarray(a, dtype=float)
    return {k: float(np.percentile(a, q)) for k, q in
            (("min", 0), ("p50", 50), ("p90", 90), ("p99", 99), ("p99.9", 99.9), ("max", 100))} | {"mean": float(a.mean())}


def main(path):
    rows = [json.loads(l) for l in open(path)]
    setup, shots = rows[0], rows[1:]
    k = setup["routes"]
    cyc = setup.get("shell_clock_cycle_ns", 4)
    out = {"file": path, "transfers": len(shots), "routes": k}
    svc = [s["service_cycles"] / max(s["service_samples"], 1) for s in shots]
    out["service_round_trip_ns_per_record"] = pct(np.array(svc) * cyc)
    for key in ("dispatch", "queue", "return"):
        vals = [r[f"{key}_cycles"] for s in shots for r in s["routes"] if r[f"{key}_samples"] == 1]
        out[f"{key}_ns"] = pct(np.array(vals) * cyc)
    helios = [int(r["payload"][2:6], 16) for s in shots for r in s["routes"]]
    out["helios_decode_cycles"] = pct(helios)
    out["host_round_trip_ns"] = pct([s["host_ns"] for s in shots[1:]])
    samples_ok = all(s["service_samples"] == k for s in shots)
    out["all_transfers_one_sample_per_record"] = samples_ok
    print(json.dumps(out, indent=1))


if __name__ == "__main__":
    main(sys.argv[1])
