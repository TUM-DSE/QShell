"""Results table and draft figure of the lattice-surgery sweep.

    report.py --sweep DIR --calibration a72-r02.json --qshell-overhead DIR --out DIR

Reads each point's ``score.json`` and ``latency.csv`` (run.py) and writes ``results.json``,
``results.md``, ``ler.csv``, ``latency.csv`` and ``lattice_surgery.{pdf,png}``.

QShell overhead comes from the Fig. 7 MicroBlossom benches (``--qshell-overhead``: their
per-run logs). Two figures are reported because the A72 slot carries no QShell records yet:

    fast path   PL cycles the QShell service adapter adds to one job's request and response
                records (BeginJob and EndJob of the host-driven lane), 4 ns per cycle
    MMIO path   extra 32-bit provider accesses the QShell framing adds when the CPU moves the
                records itself (R5 packet-queue lane), costed with the A72 fit
"""

from __future__ import annotations

import argparse
import csv
import json
import re
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402

T_CLK_NS = 4.0
OBS = ("ZZ", "Z_A", "Z_B", "patches", "any")
LABEL = {
    "ZZ": "ZZ outcome",
    "Z_A": "patch A ($Z_A$)",
    "Z_B": "patch B ($Z_B$)",
    "patches": "either patch",
    "any": "any observable",
}


def fields(line: str) -> dict:
    return {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)\b", line)}


def qshell_overhead(directory: Path, fit: dict) -> dict:
    fast = {}
    for lane in ("micro-v80-d3", "micro-v80-d9"):
        for case in ("zero", "nonzero"):
            rows = [
                fields(l) | {"path": l.split("path=")[1].split()[0]}
                for l in (directory / lane / f"{case}-0.log").read_text().splitlines()
                if l.startswith("TRANSACTION ")
            ]
            last = max(r["command"] for r in rows)
            added = 0
            for command in (0, last):  # BeginJob (request) and EndJob (response)
                n = next(
                    r for r in rows if r["command"] == command and r["path"] == "native"
                )
                q = next(
                    r for r in rows if r["command"] == command and r["path"] == "qshell"
                )
                added += q["cycles"] - n["cycles"]
            fast[f"{lane}/{case}"] = added
    mmio = {}
    for lane in ("micro-v80-r5-d3", "micro-v80-r5-d9"):
        for case in ("zero", "nonzero"):
            passes = {}
            for mode in ("native", "qshell"):
                line = next(
                    l
                    for l in (directory / lane / f"{case}-{mode}-0.log")
                    .read_text()
                    .splitlines()
                    if l.startswith("R5_SERVICE_PL_PASS ")
                )
                passes[mode] = fields(line)
            reads = (
                passes["qshell"]["provider_reads"] - passes["native"]["provider_reads"]
            )
            writes = (
                passes["qshell"]["provider_writes"]
                - passes["native"]["provider_writes"]
            )
            mmio[f"{lane}/{case}"] = {
                "reads": reads,
                "writes": writes,
                "pl_cycles": passes["qshell"]["cycles"] - passes["native"]["cycles"],
            }
    if len(set(fast.values())) != 1:
        raise ValueError(f"fast-path adapter overhead differs between graphs: {fast}")
    cycles = next(iter(fast.values()))
    # Provider registers answer without accelerator stalls: 3 bus cycles per read, as the
    # accelerator's non-obstacle registers in the trace.
    worst = max(mmio.values(), key=lambda m: (m["reads"], m["writes"]))
    mmio_ns = (
        worst["reads"] * (fit["a_ns_per_read"] + 3 * T_CLK_NS)
        + worst["writes"] * fit["b_ns_per_write"]
    )
    return {
        "fast_path_cycles": cycles,
        "fast_path_ns": cycles * T_CLK_NS,
        "fast_path_source": fast,
        "mmio_path_accesses": worst,
        "mmio_path_ns": mmio_ns,
        "mmio_path_source": mmio,
    }


def load_points(sweep: Path) -> list[dict]:
    points = []
    for score_path in sorted(sweep.glob("p*/score.json")):
        score = json.loads(score_path.read_text())
        with open(score_path.parent / "latency.csv") as f:
            rows = list(csv.DictReader(f))
        lane = score_path.parent / "qshell-score.json"
        points.append(
            {
                "p": score["p"],
                "score": score,
                "latency": rows,
                "qshell_lane": json.loads(lane.read_text()) if lane.exists() else None,
            }
        )
    return sorted(points, key=lambda x: x["p"])


def pct(values: np.ndarray, q: float) -> float:
    return float(np.percentile(values, q, method="inverted_cdf"))


def summarize(points: list[dict], overhead: dict) -> list[dict]:
    out = []
    for point in points:
        decoders = point["score"]["decoders"]
        lat = point["latency"]
        decode = np.array([float(r["decode_ns"]) for r in lat])
        cycles = np.array([int(r["decode_read_cycles"]) for r in lat])
        out.append(
            {
                "p": point["p"],
                "shots": point["score"]["shots"],
                "ler": {
                    name: {obs: decoders[name][obs] for obs in OBS} for name in decoders
                },
                "paired": point["score"].get("paired_vs_microblossom", {}),
                "qshell_lane": point["qshell_lane"],
                "latency": {
                    "mean_defects": float(np.mean([int(r["defects"]) for r in lat])),
                    "mean_obstacles": float(
                        np.mean([int(r["obstacles"]) for r in lat])
                    ),
                    "mean_reads": float(np.mean([int(r["decode_reads"]) for r in lat])),
                    "mean_writes": float(
                        np.mean([int(r["decode_writes"]) for r in lat])
                    ),
                    "accelerator_read_cycles_p50": pct(cycles, 50),
                    "accelerator_read_cycles_p99": pct(cycles, 99),
                    "decode_ns_p50": pct(decode, 50),
                    "decode_ns_p99": pct(decode, 99),
                    "decode_ns_mean": float(decode.mean()),
                    "decode_ns_max": float(decode.max()),
                    "with_fast_path_ns_p50": pct(decode, 50) + overhead["fast_path_ns"],
                    "with_fast_path_ns_p99": pct(decode, 99) + overhead["fast_path_ns"],
                    "with_mmio_path_ns_p50": pct(decode, 50) + overhead["mmio_path_ns"],
                    "with_mmio_path_ns_p99": pct(decode, 99) + overhead["mmio_path_ns"],
                },
            }
        )
    return out


def fmt_ler(x: dict) -> str:
    low, high = x["wilson95"]
    return f"{x['ler']:.2e} [{low:.1e}, {high:.1e}] ({x['failures']})"


def markdown(rows: list[dict], overhead: dict, fit: dict) -> str:
    lines = [
        "## Logical error rate per shot (MicroBlossom RTL, 95% Wilson intervals, failures)",
        "",
        "| p | shots | ZZ outcome | patch A | patch B | either patch | any |",
        "|---|---:|---|---|---|---|---|",
    ]
    for r in rows:
        mb = r["ler"]["microblossom-rtl"]
        lines.append(
            f"| {r['p']:g} | {r['shots']} | "
            + " | ".join(fmt_ler(mb[o]) for o in OBS)
            + " |"
        )
    lines += [
        "",
        "## Cross-check: failures per decoder on the same shots",
        "",
        "| p | decoder | ZZ | Z_A | Z_B | either patch | any |",
        "|---|---|---:|---:|---:|---:|---:|",
    ]
    for r in rows:
        for name in (
            "microblossom-rtl",
            "fusion-blossom-integer",
            "pymatching-integer",
            "pymatching-dem",
        ):
            if name in r["ler"]:
                lines.append(
                    f"| {r['p']:g} | {name} | "
                    + " | ".join(str(r["ler"][name][o]["failures"]) for o in OBS)
                    + " |"
                )
    lines += [
        "",
        "## Paired comparison on the same shots (any observable wrong): shots only MicroBlossom fails / "
        "only the reference fails, exact McNemar p-value",
        "",
        "| p | vs fusion-blossom (same integer graph) | vs PyMatching (same integer graph) | vs PyMatching (DEM weights) |",
        "|---|---|---|---|",
    ]
    for r in rows:
        cells = []
        for name in ("fusion-blossom-integer", "pymatching-integer", "pymatching-dem"):
            x = r["paired"].get(name, {}).get("any")
            cells.append(
                f"{x['only_microblossom_fails']} / {x['only_reference_fails']} (p = {x['p_value']:.3f})"
                if x
                else "–"
            )
        lines.append(f"| {r['p']:g} | " + " | ".join(cells) + " |")
    lines += [
        "",
        "## Decode latency, modeled from rose A72 measurements (r02), 4 ns accelerator clock",
        "",
        "| p | defects | obstacles | MMIO reads | MMIO writes | accel. read cycles p50 / p99 | decode p50 | decode p99 | mean | max |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in rows:
        l = r["latency"]
        lines.append(
            f"| {r['p']:g} | {l['mean_defects']:.1f} | {l['mean_obstacles']:.1f} | {l['mean_reads']:.1f} | "
            f"{l['mean_writes']:.1f} | {l['accelerator_read_cycles_p50']:.0f} / {l['accelerator_read_cycles_p99']:.0f} | "
            f"{l['decode_ns_p50'] / 1e3:.2f} µs | {l['decode_ns_p99'] / 1e3:.2f} µs | {l['decode_ns_mean'] / 1e3:.2f} µs | "
            f"{l['decode_ns_max'] / 1e3:.2f} µs |"
        )
    lines += [
        "",
        "Model: t = a·reads + b·writes + c + 4 ns · accelerator cycles of the reads, with "
        f"a = {fit['a_ns_per_read']:.1f} ns, b = {fit['b_ns_per_write']:.1f} ns, c = {fit['c_ns']:.1f} ns "
        f"(fit to {fit['cases_used']}/{fit['cases']} r02 cases, R² = {fit['r2_used']:.4f}). Defects, "
        "reads and writes are means per shot.",
        "",
        "## QShell overhead",
        "",
        f"* Fast path (service adapter, PL): +{overhead['fast_path_cycles']} cycles = "
        f"{overhead['fast_path_ns']:.0f} ns per job (request + response record).",
        f"* MMIO record path (records moved by the CPU through the packet-queue provider): "
        f"+{overhead['mmio_path_accesses']['reads']} reads, +{overhead['mmio_path_accesses']['writes']} writes "
        f"= {overhead['mmio_path_ns'] / 1e3:.2f} µs per job at A72 costs.",
        "",
        "| p | decode + fast path p50 / p99 | decode + MMIO path p50 / p99 |",
        "|---|---:|---:|",
    ]
    for r in rows:
        l = r["latency"]
        lines.append(
            f"| {r['p']:g} | {l['with_fast_path_ns_p50'] / 1e3:.2f} / {l['with_fast_path_ns_p99'] / 1e3:.2f} µs | "
            f"{l['with_mmio_path_ns_p50'] / 1e3:.2f} / {l['with_mmio_path_ns_p99'] / 1e3:.2f} µs |"
        )
    lines += [
        "",
        "## QShell service path in RTL (Fig. 7 bench: native MBQ1 core vs QShell application, "
        "host primal, CPU time excluded, 4 ns cycles)",
        "",
        "| p | shots | observables = A72 run | any-observable failures | native p50 / p99 | QShell p50 / p99 | "
        "added p50 / p99 | added mean | commands |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in rows:
        q = r["qshell_lane"]
        if not q:
            continue
        c = q["cycles"]
        lines.append(
            f"| {r['p']:g} | {q['shots']} | {q['observables_equal_to_a72']} | {q['ler']['any']['failures']} | "
            f"{c['native_p50']:.0f} / {c['native_p99']:.0f} | {c['qshell_p50']:.0f} / {c['qshell_p99']:.0f} | "
            f"{c['overhead_p50']:.0f} / {c['overhead_p99']:.0f} ({c['overhead_p50'] * 4:.0f} / {c['overhead_p99'] * 4:.0f} ns) | "
            f"{c['overhead_mean']:.1f} | {c['commands_mean']:.1f} |"
        )
    return "\n".join(lines) + "\n"


def figure(rows: list[dict], points: list[dict], out: Path) -> None:
    plt.rcParams.update({"font.size": 8, "axes.titlesize": 8, "legend.fontsize": 7})
    fig, (ax, bx) = plt.subplots(1, 2, figsize=(7.0, 2.6))
    p = np.array([r["p"] for r in rows])
    colors = {"ZZ": "C0", "Z_A": "C1", "Z_B": "C2"}
    for obs, color in colors.items():
        mb = [r["ler"]["microblossom-rtl"][obs] for r in rows]
        y = np.array([m["ler"] for m in mb])
        low = np.array([m["wilson95"][0] for m in mb])
        high = np.array([m["wilson95"][1] for m in mb])
        ok = y > 0
        ax.errorbar(
            p[ok],
            y[ok],
            yerr=[y[ok] - low[ok], high[ok] - y[ok]],
            fmt="o",
            ms=3,
            color=color,
            capsize=2,
            label=f"{LABEL[obs]}, MicroBlossom RTL",
        )
        ref = np.array([r["ler"]["pymatching-dem"][obs]["ler"] for r in rows])
        ax.plot(p[ref > 0], ref[ref > 0], "--", color=color, lw=0.8)
    ax.plot([], [], "k--", lw=0.8, label="PyMatching (same DEM)")
    ax.set_xscale("log")
    ax.set_yscale("log")
    ax.set_xlabel("physical error rate $p$ (SI1000)")
    ax.set_ylabel("logical error rate per shot")
    ax.set_title("(a) d=3 ZZ lattice surgery, one window")
    ax.legend(loc="upper left", frameon=False)
    ax.grid(True, which="both", lw=0.3, alpha=0.5)
    data, labels = [], []
    for point in points:
        data.append(np.array([float(r["decode_ns"]) for r in point["latency"]]) / 1e3)
        labels.append(f"{point['p']:g}")
    bx.violinplot(data, showmedians=True, widths=0.8)
    for i, d in enumerate(data, start=1):
        bx.plot([i - 0.3, i + 0.3], [pct(d, 99)] * 2, color="k", lw=0.8)
    bx.set_xticks(range(1, len(labels) + 1), labels, rotation=30)
    bx.set_yscale("log")
    bx.set_xlabel("physical error rate $p$")
    bx.set_ylabel("decode latency (µs)")
    bx.set_title("(b) A72 MicroBlossom decode, modeled (bar: p99)")
    bx.grid(True, axis="y", which="both", lw=0.3, alpha=0.5)
    fig.tight_layout()
    fig.savefig(out / "lattice_surgery.pdf")
    fig.savefig(out / "lattice_surgery.png", dpi=200)


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--sweep", type=Path, required=True)
    parser.add_argument("--calibration", type=Path, required=True)
    parser.add_argument("--qshell-overhead", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    fit = json.loads(args.calibration.read_text())
    overhead = qshell_overhead(args.qshell_overhead, fit)
    points = load_points(args.sweep)
    rows = summarize(points, overhead)
    (args.out / "results.json").write_text(
        json.dumps(
            {"calibration": fit, "qshell_overhead": overhead, "points": rows}, indent=1
        )
        + "\n"
    )
    (args.out / "results.md").write_text(markdown(rows, overhead, fit))
    with open(args.out / "ler.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(
            [
                "p",
                "shots",
                "decoder",
                "observable",
                "failures",
                "ler",
                "wilson95_low",
                "wilson95_high",
            ]
        )
        for r in rows:
            for name, values in r["ler"].items():
                for obs in OBS:
                    v = values[obs]
                    w.writerow(
                        [
                            r["p"],
                            r["shots"],
                            name,
                            obs,
                            v["failures"],
                            v["ler"],
                            *v["wilson95"],
                        ]
                    )
    with open(args.out / "latency.csv", "w", newline="") as f:
        w = csv.writer(f)
        keys = list(rows[0]["latency"])
        w.writerow(["p", *keys])
        for r in rows:
            w.writerow([r["p"], *(r["latency"][k] for k in keys)])
    figure(rows, points, args.out)


if __name__ == "__main__":
    main()
