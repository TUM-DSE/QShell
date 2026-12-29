"""Decode latency of the A72-driven MicroBlossom accelerator, modeled from rose measurements.

The A72 binary runs the primal phase and drives the accelerator with 32-bit MMIO. In simulation
it runs under qemu-aarch64 against the Verilator accelerator, and the bridge records the
accelerator cycles of every access (``decode.cycles``). This module turns those per-shot
access counts and accelerator cycles into time with costs measured on the V80 A72 (rose run
r02, planar-d5 accelerator, 204 cases):

    t_decode = a * reads + b * writes + c + T_CLK * (accelerator cycles of the reads)

``a``, ``b`` and ``c`` are fitted to r02's per-case decode times after subtracting the
accelerator cycles that the same cases take in simulation; they contain the A72-to-PL access
path and the primal's own work between accesses. ``T_CLK`` is the 4 ns accelerator bus clock.
Only the decode phase is modeled (load, solve and readout of the matching), as on the board;
the context reset after each decode is excluded there too.

    calibrate  fit a, b, c to r02 and check the model against r02's latency distribution
    model      apply the fit to a decoded corpus, one row per shot
"""

from __future__ import annotations

import argparse
import csv
import json
import re
from pathlib import Path

import numpy as np

T_CLK_NS = 4.0
SUFFIX_OFFSETS = {
    0x30,
    0x34,
}  # accelerator error counter, read once after the last case


def parse_cases(log: Path) -> list[dict]:
    cases = []
    for line in log.read_text().splitlines():
        if not line.startswith("A72_CASE "):
            continue
        fields = dict(token.split("=", 1) for token in line.split()[1:])
        case = {k: int(v) for k, v in fields.items() if re.fullmatch(r"\d+", v)}
        case["defects"] = (
            0 if fields["defects"] == "-" else len(fields["defects"].split(","))
        )
        cases.append(case)
    if [c["index"] for c in cases] != list(range(len(cases))):
        raise ValueError(f"{log}: cases out of order")
    return cases


def segment(cycles: Path, cases: list[dict]) -> list[dict]:
    """Split the bridge's access trace into each case's load, solve and reset accesses."""
    trace = []
    for line in cycles.read_text().splitlines():
        kind, offset, n = line.split()
        trace.append((kind, int(offset, 16), int(n)))
    end = len(trace)
    while end > 0 and trace[end - 1][1] in SUFFIX_OFFSETS and trace[end - 1][0] == "R":
        end -= 1
    total = sum(c["reads"] + c["writes"] for c in cases)
    start = end - total
    if start < 0:
        raise ValueError("trace shorter than the decoded cases")
    out = []
    position = start
    for case in cases:
        phases = {}
        for phase in ("load", "solve", "reset"):
            n = case[f"{phase}_reads"] + case[f"{phase}_writes"]
            accesses = trace[position : position + n]
            position += n
            reads = [a for a in accesses if a[0] == "R"]
            writes = [a for a in accesses if a[0] == "W"]
            if (
                len(reads) != case[f"{phase}_reads"]
                or len(writes) != case[f"{phase}_writes"]
            ):
                raise ValueError(
                    f"case {case['index']} {phase}: trace does not match its counts"
                )
            phases[phase] = {
                "reads": len(reads),
                "writes": len(writes),
                "read_cycles": sum(a[2] for a in reads),
                "write_cycles": sum(a[2] for a in writes),
            }
        decode = {
            key: phases["load"][key] + phases["solve"][key]
            for key in ("reads", "writes", "read_cycles", "write_cycles")
        }
        out.append(
            {
                "index": case["index"],
                "defects": case["defects"],
                "obstacles": case["obstacles"],
                **{f"decode_{k}": v for k, v in decode.items()},
                **{f"{p}_{k}": v for p, d in phases.items() for k, v in d.items()},
            }
        )
    if position != end:
        raise ValueError("trace has accesses outside the decoded cases")
    return out


def robust_fit(x: np.ndarray, y: np.ndarray, rounds: int = 5, k: float = 4.0):
    keep = np.ones(len(y), dtype=bool)
    for _ in range(rounds):
        coef, *_ = np.linalg.lstsq(x[keep], y[keep], rcond=None)
        residual = y - x @ coef
        mad = np.median(np.abs(residual[keep] - np.median(residual[keep])))
        new = np.abs(residual) <= k * 1.4826 * max(mad, 1e-9)
        if np.array_equal(new, keep):
            break
        keep = new
    return coef, keep


def calibrate(args: argparse.Namespace) -> None:
    hardware = parse_cases(args.hardware_log)
    simulated = parse_cases(args.sim_log)
    if len(hardware) != len(simulated):
        raise ValueError("hardware and simulation decoded different case sets")
    for h, s in zip(hardware, simulated):
        for key in (
            "defects",
            "load_reads",
            "load_writes",
            "solve_reads",
            "solve_writes",
            "obstacles",
        ):
            if h[key] != s[key]:
                raise ValueError(
                    f"case {h['index']}: {key} differs between board and simulation"
                )
    rows = segment(args.sim_cycles, simulated)
    tick_ns = 1e9 / args.counter_hz
    measured = np.array([h["decode_ticks"] * tick_ns for h in hardware])
    stall = np.array([r["decode_read_cycles"] * T_CLK_NS for r in rows])
    x = np.column_stack(
        [
            [r["decode_reads"] for r in rows],
            [r["decode_writes"] for r in rows],
            np.ones(len(rows)),
        ]
    )
    coef, keep = robust_fit(x, measured - stall)
    predicted = x @ coef + stall
    residual = measured - predicted
    r2 = (
        1
        - (residual[keep] ** 2).sum()
        / ((measured[keep] - measured[keep].mean()) ** 2).sum()
    )
    summary = (
        json.loads(args.hardware_summary.read_text()) if args.hardware_summary else None
    )
    result = {
        "schema": "qshell.lattice-surgery.a72-latency-calibration/1",
        "source": {
            "hardware_log": str(args.hardware_log),
            "sim_log": str(args.sim_log),
            "sim_cycles": str(args.sim_cycles),
            "counter_hz": args.counter_hz,
        },
        "model": "t = a*reads + b*writes + c + 4 ns * accelerator read cycles (decode phase)",
        "a_ns_per_read": coef[0],
        "b_ns_per_write": coef[1],
        "c_ns": coef[2],
        "cases": len(rows),
        "cases_used": int(keep.sum()),
        "r2_used": r2,
        "median_abs_residual_ns": float(np.median(np.abs(residual[keep]))),
        "per_case_prediction": {
            "p50_ns": float(np.percentile(predicted, 50, method="inverted_cdf")),
            "p99_ns": float(np.percentile(predicted, 99, method="inverted_cdf")),
            "mean_ns": float(predicted.mean()),
        },
        "per_case_first_pass_measured": {
            "p50_ns": float(np.percentile(measured, 50, method="inverted_cdf")),
            "p99_ns": float(np.percentile(measured, 99, method="inverted_cdf")),
            "mean_ns": float(measured.mean()),
        },
        "hardware_summary": summary,
        "mean_read_cycles_per_read": float(
            sum(r["decode_read_cycles"] for r in rows)
            / sum(r["decode_reads"] for r in rows)
        ),
    }
    args.out.write_text(json.dumps(result, indent=1) + "\n")
    with open(args.out.with_suffix(".csv"), "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(
            [
                "index",
                "decode_reads",
                "decode_writes",
                "decode_read_cycles",
                "measured_ns",
                "predicted_ns",
                "used",
            ]
        )
        for r, m, p, k in zip(rows, measured, predicted, keep):
            writer.writerow(
                [
                    r["index"],
                    r["decode_reads"],
                    r["decode_writes"],
                    r["decode_read_cycles"],
                    f"{m:.0f}",
                    f"{p:.0f}",
                    int(k),
                ]
            )


def model(args: argparse.Namespace) -> None:
    fit = json.loads(args.calibration.read_text())
    rows = []
    for log, cycles in zip(args.a72_log, args.cycles):
        rows += segment(cycles, parse_cases(log))
    fieldnames = list(rows[0]) + ["accelerator_ns", "access_ns", "decode_ns"]
    latencies = []
    with open(args.out, "w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        for shot, r in enumerate(rows):
            access = (
                fit["a_ns_per_read"] * r["decode_reads"]
                + fit["b_ns_per_write"] * r["decode_writes"]
                + fit["c_ns"]
            )
            accelerator = T_CLK_NS * r["decode_read_cycles"]
            r = {
                **r,
                "index": shot,
                "accelerator_ns": round(accelerator, 1),
                "access_ns": round(access, 1),
                "decode_ns": round(access + accelerator, 1),
            }
            latencies.append(access + accelerator)
            writer.writerow(r)
    latencies = np.array(latencies)
    print(
        json.dumps(
            {
                "shots": len(latencies),
                "p50_ns": float(np.percentile(latencies, 50, method="inverted_cdf")),
                "p99_ns": float(np.percentile(latencies, 99, method="inverted_cdf")),
                "mean_ns": float(latencies.mean()),
                "max_ns": float(latencies.max()),
            }
        )
    )


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    commands = parser.add_subparsers(dest="command", required=True)
    cal = commands.add_parser("calibrate")
    cal.add_argument(
        "--hardware-log",
        type=Path,
        required=True,
        help="r02 decode capture (A72_CASE lines)",
    )
    cal.add_argument("--hardware-summary", type=Path)
    cal.add_argument("--counter-hz", type=float, default=100e6)
    cal.add_argument(
        "--sim-log", type=Path, required=True, help="simulated decode of the same cases"
    )
    cal.add_argument("--sim-cycles", type=Path, required=True)
    cal.add_argument("--out", type=Path, required=True)
    mod = commands.add_parser("model")
    mod.add_argument("--calibration", type=Path, required=True)
    mod.add_argument("--a72-log", type=Path, nargs="+", required=True)
    mod.add_argument("--cycles", type=Path, nargs="+", required=True)
    mod.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    {"calibrate": calibrate, "model": model}[args.command](args)


if __name__ == "__main__":
    main()
