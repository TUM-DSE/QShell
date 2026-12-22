"""Run the workload and capacity models on RTL results and draw the paper figures.

Input: a directory written by evaluate-rtl. Output (inside it):
  results/   model outputs as JSON, plus comparison.json/.md against the paper
  figures/   the paper's figures as PDFs
  metadata/plot-evaluation.json   SHA-256 of every consumed and produced file

Regenerated from the RTL results:
  logical_error_rate.pdf   Fig. 8  (needs all seven error rates)
  routing_fallback.pdf     Fig. 9  (needs p=0.005; rows need qubits x 100 shots)
  capacity_overview.pdf    Fig. 6  (capacity model; streams from Fig. 9)
  qshell_latency_breakdown.pdf  Fig. 7  (from evaluate-latency results in <input>/latency or
                                         --latency; otherwise from the submitted measurements)
Drawn from shipped data, not regenerated:
  motivation_gap.pdf            Fig. 1  (values stated in the paper)
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

import numpy as np

import artifact_common as common
import capacity_model
import evaluate_latency
import tables
import workload_model
from publication_statistics import wilson_score_interval


def load_point(point: Path) -> dict | None:
    needed = [point / "score.json", point / "predictions.json", point / "kernel_cycles.json",
              point / "corpus/truth/observables.npy"]
    if not all(path.exists() for path in needed):
        return None
    score = json.loads(needed[0].read_text())
    predictions = json.loads(needed[1].read_text())
    cycles = json.loads(needed[2].read_text())
    identity = score["input_manifest_sha256"]
    if predictions["input_manifest_sha256"] != identity or cycles["input_manifest_sha256"] != identity:
        raise ValueError(f"{point}: predictions, counters and score disagree")
    measured = np.load(needed[3], allow_pickle=False)[:, 0].astype(int).tolist()
    corrections = [row[0] for row in predictions["predicted_observables"]]
    counters = cycles["kernel_cycles"]
    if not len(measured) == len(corrections) == len(counters) == score["shots"]:
        raise ValueError(f"{point}: incomplete shot data")
    return {"score": score, "measured": measured, "corrections": corrections,
            "counters": counters}


def decoder_only(points: dict[str, dict]) -> dict:
    rows = []
    for p, data in points.items():
        score = data["score"]
        interval = wilson_score_interval(score["logical_failures"], score["shots"])
        rows.append({"distance": 9, "rounds": 9, "p": p, "shots": score["shots"],
                     "failures": score["logical_failures"],
                     "ler_per_shot": score["logical_error_rate_per_shot"],
                     "wilson95_lower": interval["lower"], "wilson95_upper": interval["upper"],
                     "input_manifest_sha256": score["input_manifest_sha256"]})
    return {"classification": "RTL-backed functional simulation", "rows": rows}


def close(a, b, tolerance=0.0):
    return abs(a - b) <= tolerance


def compare(results: dict, reference: Path) -> list[dict]:
    """Numeric comparison against the values behind the paper's figures."""
    checks = []

    def add(item, regenerated, paper, match):
        checks.append({"item": item, "regenerated": regenerated, "paper": paper,
                       "match": bool(match)})

    if "decoder_only" in results:
        paper = {r["p"]: r for r in json.loads((reference / "decoder_only_ler.json").read_text())["rows"]}
        corpora = json.loads((reference / "rtl_corpora.json").read_text())["points"]
        for row in results["decoder_only"]["rows"]:
            if row["shots"] != paper[row["p"]]["shots"]:
                continue
            add(f"Fig. 8 decoder-only failures p={row['p']}", row["failures"],
                paper[row["p"]]["failures"], row["failures"] == paper[row["p"]]["failures"])
            add(f"syndrome set identity p={row['p']}", row["input_manifest_sha256"],
                corpora[row["p"]]["input_manifest_sha256"],
                row["input_manifest_sha256"] == corpora[row["p"]]["input_manifest_sha256"])
    if "figure8" in results:
        paper = json.loads((reference / "figure8.json").read_text())
        for panel in ("top", "bottom"):
            index = {(r["policy"], r["p"], r["patches"]): r for r in paper[panel]}
            for row in results["figure8"][panel]:
                ref = index.get((row["policy"], row["p"], row["patches"]))
                if ref is None or ref["shots"] != row["shots"]:
                    continue
                add(f"Fig. 8{'a' if panel == 'top' else 'b'} {row['policy']} p={row['p']} "
                    f"qubits={row['patches']} LER", row["ler_per_shot"], ref["ler_per_shot"],
                    row["logical_failures"] == ref["logical_failures"] and row["drops"] == ref["drops"])
    if "figure9" in results and results.get("figure9_shots") == common.SHOTS:
        paper = {(r["policy"], r["patches"]): r
                 for r in json.loads((reference / "figure9.json").read_text())["rows"]}
        for row in results["figure9"]["rows"]:
            ref = paper.get((row["policy"], row["patches"]))
            if ref is None:
                continue
            add(f"Fig. 9 {row['policy']} qubits={row['patches']} p99 ns / backlog",
                [row["p99_latency_ns"], row["unfinished_jobs"]],
                [ref["p99_latency_ns"], ref["unfinished_jobs"]],
                row["p99_latency_ns"] == ref["p99_latency_ns"]
                and row["unfinished_jobs"] == ref["unfinished_jobs"])
    paper = json.loads((reference / "paper_tables.json").read_text())
    for name, values in results["tables"]["table2_percent"].items():
        add(f"Table 2 {name} LUT/FF/BRAM %", values, paper["table2_percent"][name],
            tables.matches_paper(values, paper["table2_percent"][name],
                                 paper["table2_decimals"][name]))
    for name, value in results["tables"]["space_overhead"].items():
        add(f"Space overhead {name} (pp of V80 LUTs)", value["lut_pp"],
            paper["space_overhead_pp"][name], round(value["lut_pp"], 1) == paper["space_overhead_pp"][name])
    if "capacity" in results:
        cap = results["capacity"]
        expected = paper["capacity"]
        helios = round(cap["single"]["QShell (Helios)"]["x"][-1], 1)
        micro = round(cap["single"]["QShell (MicroBlossom)"]["x"][-1], 1)
        add("Fig. 6a ten Helios d9 services, LUT %", helios,
            expected["helios_ten_services_lut_percent"], helios == expected["helios_ten_services_lut_percent"])
        add("Fig. 6a ten MicroBlossom d9 services, LUT %", micro,
            expected["microblossom_ten_services_lut_percent"],
            micro == expected["microblossom_ten_services_lut_percent"])
        fixed, ideal = cap["mixed"]["Fixed slots"][-1], cap["mixed"]["Ideal packing"][-1]
        add("Fig. 6b services at full budget (fixed slots / ideal packing)", [fixed, ideal],
            [expected["mixed_fixed_slots_at_full_budget"], expected["mixed_ideal_packing_at_full_budget"]],
            [fixed, ideal] == [expected["mixed_fixed_slots_at_full_budget"],
                               expected["mixed_ideal_packing_at_full_budget"]])
        space = cap["space_components"]
        static = round(100 * (space["Decoders"][0] + space["Shell"][0]), 1)
        free = round(100 * space["Free"][1], 1)
        add("Fig. 6c static Helios + infrastructure, LUT %", static,
            expected["static_helios_lut_percent"], static == expected["static_helios_lut_percent"])
        add("Fig. 6c free with ten slots, LUT %", free, expected["slots_free_percent"],
            free == expected["slots_free_percent"])
        if results.get("figure9_shots") != common.SHOTS:
            return checks
        add("Fig. 6c streams (static / slots / timesharing)",
            [cap["streams"]["static"], cap["streams"]["slots"], cap["streams"]["timesharing_near_overload"]],
            [expected["streams"]["static"], expected["streams"]["slots"],
             expected["streams"]["timesharing_near_overload"]],
            cap["streams"] == expected["streams"])
    return checks


def write_comparison(results_dir: Path, checks: list[dict]) -> None:
    common.write_json(results_dir / "comparison.json", checks)
    lines = ["# Regenerated values vs. the paper", "",
             f"{sum(c['match'] for c in checks)} of {len(checks)} compared values match exactly.", "",
             "| Item | Regenerated | Paper | Match |", "|---|---|---|---|"]
    for c in checks:
        lines.append(f"| {c['item']} | {c['regenerated']} | {c['paper']} | "
                     f"{'yes' if c['match'] else '**no**'} |")
    (results_dir / "comparison.md").write_text("\n".join(lines) + "\n")


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(prog="plot-evaluation", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--input", type=Path, required=True,
                        help="directory written by evaluate-rtl")
    parser.add_argument("--latency", type=Path,
                        help="directory written by evaluate-latency (default: --input, if it holds "
                             "latency/ results; otherwise Fig. 7 uses the submitted measurements)")
    args = parser.parse_args(argv)
    base = common.share()
    reference = base / "reference"
    run = args.input
    if not (run / "rtl").is_dir():
        raise SystemExit(f"{run} has no rtl/ results; run evaluate-rtl first")
    results_dir, figures = run / "results", run / "figures"
    results_dir.mkdir(exist_ok=True)
    figures.mkdir(exist_ok=True)
    import paper_plots  # after argument parsing: loads fonts

    points = {p: data for p in common.RATES
              if (data := load_point(run / "rtl" / f"p{p}")) is not None}
    if not points:
        raise SystemExit("no complete error rate found under rtl/; did evaluate-rtl finish?")
    produced, skipped = [], []
    results: dict = {}

    report_tables = tables.compute(base / "inspection" / "implementation-reports")
    capacity_inputs = json.loads((reference / "capacity_inputs.json").read_text())
    mismatches = tables.check_capacity_inputs(report_tables["capacity_inputs_from_reports"],
                                              capacity_inputs)
    if mismatches:
        raise SystemExit("capacity inputs disagree with the reports: " + "; ".join(mismatches))
    results["tables"] = report_tables
    common.write_json(results_dir / "tables.json", report_tables)

    # Services that fit the V80 next to the shell: the projection used by both models.
    probe = capacity_model.model(capacity_inputs, {"p": 0.005, "rows": [
        {"policy": "Static", "patches": 1, "unfinished_jobs": 0},
        {"policy": "QShell", "patches": 1, "unfinished_jobs": 0}]})
    services = probe["single_services"]

    results["decoder_only"] = decoder_only(points)
    common.write_json(results_dir / "decoder_only_ler.json", results["decoder_only"])

    if set(points) == set(common.RATES):
        results["figure8"] = workload_model.figure8(points, services)
        common.write_json(results_dir / "figure8.json", results["figure8"])
        paper_plots.logical_error_rate(results["figure8"], results["decoder_only"], figures)
        produced.append("logical_error_rate.pdf (Fig. 8)")
    else:
        missing = sorted(set(common.RATES) - set(points), key=float)
        skipped.append(f"logical_error_rate.pdf (Fig. 8): missing p={', '.join(missing)}")

    load = points.get(workload_model.LOAD_P)
    if load is not None:
        shots = len(load["counters"])
        supported = [q for q in workload_model.FIG9_QUBITS
                     if q * workload_model.FIG9_PERIODS <= shots]
        dropped = [q for q in workload_model.FIG9_QUBITS if q not in supported]
        results["figure9"] = workload_model.figure9(load["counters"], services, supported)
        results["figure9_shots"] = shots
        common.write_json(results_dir / "figure9.json", results["figure9"])
        if dropped:
            skipped.append(f"Fig. 9 rows for {dropped} qubits: need qubits x 100 shots, have {shots}")
        paper_plots.routing_fallback(results["figure9"], figures)
        produced.append("routing_fallback.pdf (Fig. 9)" + (" [partial]" if dropped else ""))
        if any(r["policy"] == "Static" and r["unfinished_jobs"] == 0 for r in results["figure9"]["rows"]):
            results["capacity"] = capacity_model.model(capacity_inputs, results["figure9"])
            common.write_json(results_dir / "capacity.json", results["capacity"])
            paper_plots.capacity_overview(results["capacity"], figures)
            produced.append("capacity_overview.pdf (Fig. 6)")
    else:
        skipped.append("routing_fallback.pdf (Fig. 9) and capacity_overview.pdf (Fig. 6): "
                       "missing p=0.005")

    latency = (args.latency or run) / "latency"
    measured = latency / "figure7_latency.json", latency / "figure7_r5_latency.json"
    latency_checks = []
    if all(path.exists() for path in measured):
        host, r5 = (json.loads(path.read_text()) for path in measured)
        if len(host["points"]) == 6 and len(r5["points"]) == 2:
            lanes = {p["id"]: p for p in host["points"] + r5["points"]}
            latency_checks = evaluate_latency.compare(
                lanes, evaluate_latency.reference_points(reference))
            paper_plots.latency_breakdown(host, r5, figures)
            produced.append(f"qshell_latency_breakdown.pdf (Fig. 7, evaluate-latency results in {latency})")
    if not latency_checks:
        paper_plots.latency_breakdown(json.loads((reference / "figure7_latency.json").read_text()),
                                      json.loads((reference / "figure7_r5_latency.json").read_text()),
                                      figures)
        produced.append("qshell_latency_breakdown.pdf (Fig. 7, submitted measurements; "
                        "run evaluate-latency to regenerate)")
    paper_plots.motivation_gap(json.loads((reference / "stated_values.json").read_text())["figure1"],
                               figures)
    produced.append("motivation_gap.pdf (Fig. 1, stated values)")

    checks = compare(results, reference) + latency_checks
    write_comparison(results_dir, checks)
    common.write_metadata(run, "plot-evaluation", {
        "input": str(run), "rates": sorted(points, key=float),
        "shots": {p: len(d["counters"]) for p, d in points.items()},
        "services": services, "figures": produced, "skipped": skipped,
        "implementation_reports_sha256": common.file_hashes(
            base / "inspection" / "implementation-reports", ("*/*.rpt",)),
        "reference_sha256": common.file_hashes(reference, ("*.json",)),
        "comparison": {"matching": sum(c["match"] for c in checks), "compared": len(checks)}})
    print("plot-evaluation: wrote figures to", figures)
    for item in produced:
        print("  ", item)
    for item in skipped:
        print("   skipped:", item)
    matching = sum(c["match"] for c in checks)
    print(f"  comparison with the paper: {matching}/{len(checks)} values match "
          f"({results_dir / 'comparison.md'})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
