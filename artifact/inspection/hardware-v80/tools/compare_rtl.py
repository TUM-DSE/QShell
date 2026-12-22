"""Compare hardware replay responses with RTL simulator responses, bit for bit.

The native Helios response is: iteration count (1 B), cycle count (2 B, big
endian), then the corrections. Both the corrections and the cycle count must
match. Usage: compare_rtl.py <replay.jsonl> <sim responses> [<sim responses> ...]
Simulator shards are concatenated in order; shot indices restart per shard and
are re-based by line order.
"""

import json
import sys


def main():
    hw_path, sim_paths = sys.argv[1], sys.argv[2:]
    rows = [json.loads(l) for l in open(hw_path)]
    setup, shots = rows[0], rows[1:]
    if setup["routes"] != 1:
        raise SystemExit("bit-exact comparison expects one route")
    hw = [s["routes"][0]["payload"] for s in shots]
    sim = []
    for path in sim_paths:
        sim += [line.split()[1] for line in open(path) if line.strip()]
    n = min(len(hw), len(sim))
    mismatch = [i for i in range(n) if hw[i] != sim[i]]
    cyc_mismatch = [i for i in range(n) if hw[i][2:6] != sim[i][2:6]]
    out = {"hardware": hw_path, "compared_shots": n, "byte_exact_mismatches": len(mismatch),
           "cycle_count_mismatches": len(cyc_mismatch), "first_mismatches": mismatch[:5]}
    print(json.dumps(out))
    sys.exit(1 if mismatch else 0)


if __name__ == "__main__":
    main()
