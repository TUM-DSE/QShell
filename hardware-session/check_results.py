#!/usr/bin/env python3
"""Independent byte-exact checks of QShell replay output (no device access).

  check_results.py mixed <result.jsonl> <manifest.tsv>
      every round, every manifest stream: payload == expected line, exactly.
  check_results.py latency <replay.jsonl> <summarize_replay.py> <rtl.resp>...
      single-route `qshell replay` output: every payload == RTL response, then
      p50/p99 of the service round trip and host round trip.
Prints one JSON object; exit 1 on any mismatch or missing record.
"""
import json
import subprocess
import sys
from pathlib import Path


def mixed(result, manifest):
    rows = [l.split("\t") for l in Path(manifest).read_text().splitlines() if l.strip()]
    base = Path(manifest).parent
    expected = {int(r[0]): [l.strip() for l in (base / r[9]).read_text().splitlines() if l.strip()] for r in rows}
    lines = [json.loads(l) for l in Path(result).read_text().splitlines() if l.strip()]
    setup = [l for l in lines if l.get("kind") == "setup"]
    rounds = [l for l in lines if "round" in l and "responses" in l]
    n = len(next(iter(expected.values())))
    mismatches, missing = [], []
    for r in rounds:
        got = {x["endpoint"]: x["payload"] for x in r["responses"]}
        for ep, answers in expected.items():
            if ep not in got:
                missing.append((r["round"], ep))
            elif got[ep] != answers[r["round"]]:
                mismatches.append({"round": r["round"], "endpoint": ep,
                                   "first_diff_byte": next(i // 2 for i in range(0, min(len(got[ep]), len(answers[r["round"]])), 2)
                                                           if got[ep][i:i + 2] != answers[r["round"]][i:i + 2])
                                   if len(got[ep]) == len(answers[r["round"]]) else "length"})
    ok = len(setup) == 1 and len(rounds) == n and sorted(r["round"] for r in rounds) == list(range(n)) \
        and not mismatches and not missing
    out = {"check": "mixed", "result": str(result), "manifest": str(manifest), "streams": sorted(expected),
           "rounds": len(rounds), "expected_rounds": n, "records": len(rounds) * len(expected),
           "mismatches": len(mismatches), "missing": len(missing), "first_mismatches": mismatches[:5],
           "byte_exact": ok}
    print(json.dumps(out))
    return 0 if ok else 1


def latency(result, summarize, shards):
    lines = [json.loads(l) for l in Path(result).read_text().splitlines() if l.strip()]
    setup, shots = lines[0], lines[1:]
    if setup.get("routes") not in (1, None):
        print(json.dumps({"check": "latency", "error": "expects one route"}))
        return 1
    rtl = [l.split()[1] for s in shards for l in Path(s).read_text().splitlines() if l.strip()]
    hw = [s["routes"][0]["payload"] for s in shots]
    mismatch = [i for i, p in enumerate(hw) if i >= len(rtl) or p != rtl[i]]
    summary = json.loads(subprocess.run([sys.executable, summarize, str(result)], capture_output=True,
                                        text=True, check=True).stdout)
    out = {"check": "latency", "result": str(result), "shots": len(hw), "byte_exact_mismatches": len(mismatch),
           "first_mismatches": mismatch[:5],
           "service_ns": {k: summary["service_round_trip_ns_per_record"][k] for k in ("p50", "p99", "max")},
           "host_ns": {k: summary["host_round_trip_ns"][k] for k in ("p50", "p99", "max")},
           "helios_decode_cycles": {k: summary["helios_decode_cycles"][k] for k in ("p50", "p99", "max")},
           "byte_exact": not mismatch and len(hw) > 0}
    print(json.dumps(out))
    return 0 if out["byte_exact"] else 1


if __name__ == "__main__":
    if sys.argv[1] == "mixed":
        sys.exit(mixed(sys.argv[2], sys.argv[3]))
    if sys.argv[1] == "latency":
        sys.exit(latency(sys.argv[2], sys.argv[3], sys.argv[4:]))
    sys.exit(f"unknown check {sys.argv[1]}")
