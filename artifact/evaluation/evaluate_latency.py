"""Rerun the Fig. 7 native-versus-QShell latency simulations (Verilator).

Each of the eight lanes simulates the RTL of one Fig. 7 bar twice, once with the
decoder's native interface and once wrapped as a QShell (QSH2) service, on the same
workload, and counts 4 ns clock cycles:

  Helios U280/V80 d=3, V80 d=9   native and wrapped decoders side by side; first
                                 request handshake to last correction handshake;
                                 zero and directed nonzero syndromes (testbench
                                 checks every response against reference values)
  MicroBlossom U280/V80 d=3,     host-driven: the Rust primal drives the native MBQ1
  V80 d=9                        core and the QSH2 application through a binary
                                 bridge; first BeginJob to last EndJob response over
                                 the complete command sequence (CPU time excluded)
  MicroBlossom V80-R5 d=3, d=9   R5 service interface: provider and accelerator RTL
                                 driven by the production C service and Rust primal
                                 compiled for the host (no ARM instructions execute)

Every case runs three times; the repetitions must agree. Corrections are checked
against the decoding graph. The models in the image were built from the RTL of the
submitted measurements: the build hashes each source tree and stops unless the
digest equals the one recorded with the submitted data (latency-lanes.json lists
the source store paths and digests; nix/latency.nix rebuilds them from Git).

Output (inside --output):
  latency/lanes/<lane>/          simulator logs
  latency/figure7_latency.json   Helios and host-driven MicroBlossom points
  latency/figure7_r5_latency.json  the two V80-R5 points
  latency/comparison.md          cycle counts against the submitted paper
  figures/qshell_latency_breakdown.pdf   Fig. 7 from these measurements
  metadata/evaluate-latency.json
"""

from __future__ import annotations

import argparse
import concurrent.futures
import heapq
import json
import os
from pathlib import Path
import re
import subprocess
import sys

import artifact_common as common

CLOCK_NS = 4
REPETITIONS = 3
TIMEOUT_S = 3600


def lanes_config() -> dict:
    path = os.environ.get("QSHELL_LATENCY_LANES")
    if not path:
        raise SystemExit("QSHELL_LATENCY_LANES is not set; run the packaged evaluate-latency")
    return json.loads(Path(path).read_text())


def values(line: str) -> dict[str, int]:
    return {k: int(v) for k, v in re.findall(r"(\w+)=(-?\d+)", line)}


def run(command: list[str], log: Path) -> str:
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open("w") as stream:
        result = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT,
                                timeout=TIMEOUT_S)
    text = log.read_text()
    if result.returncode != 0:
        raise RuntimeError(f"{' '.join(command)} exited {result.returncode}; see {log}")
    return text


def interval(native: int, qshell: int) -> dict:
    if not 0 < native <= qshell:
        raise ValueError(f"implausible cycle counts {native} -> {qshell}")
    return {"native_cycles": native, "qshell_cycles": qshell,
            "native_ns": native * CLOCK_NS, "qshell_ns": qshell * CLOCK_NS,
            "added_ns": (qshell - native) * CLOCK_NS, "ratio": qshell / native}


# Helios -------------------------------------------------------------------------

def helios_tasks(name, lane, out):
    return [(name, "helios", [lane["simulator"]], out / "samples.log")]


def helios_point(name, lane, logs: dict) -> dict:
    text = logs["samples.log"]
    if "MATCHED_HELIOS_BOUNDARIES_PASS" not in text:
        raise ValueError(f"{name}: testbench did not pass")
    distance = lane["distance"]
    samples = [values(l) for l in text.splitlines() if l.startswith("SAMPLE ")]
    responses = {}
    for line in text.splitlines():
        if line.startswith("RESPONSE "):
            fields = values(line.split(" hex=")[0])
            responses[fields["kind"], fields["repetition"]] = line.split(" hex=")[1]
    kinds = range(4 if distance == 3 else 2)
    if len(samples) != len(kinds) * REPETITIONS:
        raise ValueError(f"{name}: expected {len(kinds) * REPETITIONS} samples, got {len(samples)}")
    cases = {}
    for kind in kinds:
        group = [s for s in samples if s["kind"] == kind]
        if sorted(s["repetition"] for s in group) != list(range(REPETITIONS)):
            raise ValueError(f"{name}: missing repetition of kind {kind}")
        if len({json.dumps({k: v for k, v in s.items() if k != "repetition"}, sort_keys=True)
                for s in group}) != 1:
            raise ValueError(f"{name}: repetitions of kind {kind} differ")
        hexes = {responses[kind, r] for r in range(REPETITIONS)}
        if len(hexes) != 1:
            raise ValueError(f"{name}: responses of kind {kind} differ")
        sample = group[0]
        if sample["qshell_cycles"] - sample["native_cycles"] != sample["overhead_cycles"]:
            raise ValueError(f"{name}: inconsistent sample {sample}")
        case = interval(sample["native_cycles"], sample["qshell_cycles"])
        case.update(core_cycles=sample["core_cycles"], native_response_hex=hexes.pop())
        cases["zero" if kind == 0 else "nonzero" if kind == 1 else f"directed-{kind}"] = case
    return {"cases": cases, "repetitions": REPETITIONS}


# MicroBlossom host-driven ----------------------------------------------------------

def micro_tasks(name, lane, out, host):
    graph = Path(lane["graph"])
    graph_sha = common.sha256(graph)
    tasks = []
    for kind in ("zero", "nonzero"):
        for repetition in range(REPETITIONS):
            command = [host, "--graph", str(graph), "--graph-sha256", graph_sha,
                       "--bridge", lane["simulator"]]
            if kind == "nonzero":
                command.append("--nonzero")
            tasks.append((name, f"{kind}-{repetition}", command, out / f"{kind}-{repetition}.log"))
    return tasks


def micro_point(name, lane, logs: dict) -> dict:
    manifest = json.loads(Path(lane["manifest"]).read_text())
    graph_sha = common.sha256(Path(lane["graph"]))
    if manifest["graphSha256"] != graph_sha or manifest["codeDistance"] != lane["distance"]:
        raise ValueError(f"{name}: graph does not match the RTL's manifest")
    cases = {}
    for kind in ("zero", "nonzero"):
        receipts = []
        for repetition in range(REPETITIONS):
            text = logs[f"{kind}-{repetition}.log"]
            lines = text.splitlines()
            passes = [l for l in lines if l.startswith("MICRO_MATCHED_WORKLOAD_PASS ")]
            oracles = [l for l in lines if l.startswith("MICRO_PRIMAL_RTL_ORACLE_PASS ")]
            if len(passes) != 1 or len(oracles) != 1:
                raise ValueError(f"{name} {kind}-{repetition}: missing pass lines")
            sample = values(passes[0])
            oracle = json.loads(oracles[0].split(" ", 1)[1])
            if sample["responses_equal"] != 1 or sample["clock_ns"] != CLOCK_NS:
                raise ValueError(f"{name}: native and wrapped responses differ")
            if oracle["graph_sha256"] != graph_sha or oracle["weight"] != oracle["reference_weight"]:
                raise ValueError(f"{name}: correction is not optimal on the graph")
            if oracle["defects"] != ([] if kind == "zero" else [0]):
                raise ValueError(f"{name}: unexpected defects {oracle['defects']}")
            if sample["commands"] != oracle["operations"] + 2:
                raise ValueError(f"{name}: command count disagrees with the primal")
            opcodes = {}
            for side in ("native", "qshell"):
                rows = [values(l) for l in lines
                        if l.startswith("TRANSACTION ") and f"path={side} " in l]
                if [r["command"] for r in rows] != list(range(sample["commands"])):
                    raise ValueError(f"{name}: incomplete {side} transaction log")
                for i, r in enumerate(rows):
                    if r["end_cycle"] - r["start_cycle"] != r["cycles"] or r["start_cycle"] < r["offer_cycle"]:
                        raise ValueError(f"{name}: inconsistent {side} transaction {i}")
                    if i and r["offer_cycle"] != rows[i - 1]["end_cycle"] + 1:
                        raise ValueError(f"{name}: idle cycles inserted before {side} command {i}")
                if rows[-1]["end_cycle"] - rows[0]["start_cycle"] != sample[f"{side}_cycles"]:
                    raise ValueError(f"{name}: {side} interval does not match its transactions")
                opcodes[side] = [r["opcode"] for r in rows]
            if opcodes["native"] != opcodes["qshell"]:
                raise ValueError(f"{name}: native and wrapped command sequences differ")
            case = interval(sample["native_cycles"], sample["qshell_cycles"])
            case.update(commands=sample["commands"], operations=oracle["operations"],
                        defects=oracle["defects"], correction_edges=oracle["correction_edges"],
                        weight=oracle["weight"])
            receipts.append(case)
        if any(r != receipts[0] for r in receipts):
            raise ValueError(f"{name}: repetitions of {kind} differ")
        cases[kind] = receipts[0]
    return {"cases": cases, "repetitions": REPETITIONS, "graph_sha256": graph_sha,
            "measurement_rounds": manifest["measurementRounds"],
            "physical_error_rate": manifest["physicalErrorRate"]}


# MicroBlossom V80-R5 ------------------------------------------------------------------

def r5_tasks(name, lane, out):
    tasks = []
    for kind in ("zero", "nonzero"):
        for mode in ("native", "qshell"):
            for repetition in range(REPETITIONS):
                command = [lane["simulator"]]
                if kind == "nonzero":
                    command.append("--nonzero")
                if mode == "native":
                    command.append("--native")
                tasks.append((name, f"{kind}-{mode}-{repetition}", command,
                              out / f"{kind}-{mode}-{repetition}.log"))
    return tasks


def load_graph(path: Path):
    graph = json.loads(path.read_text())
    virtual = set(graph["virtual_vertices"])
    adjacency = [[] for _ in range(graph["vertex_num"])]
    for edge in graph["weighted_edges"]:
        a, b, w = edge["l"], edge["r"], edge["w"]
        adjacency[a].append((b, w))
        adjacency[b].append((a, w))
    return graph, virtual, adjacency


def boundary_distance(defect, virtual, adjacency) -> int:
    """Minimum weight from a single defect to the boundary (Dijkstra)."""
    costs = {defect: 0}
    queue = [(0, defect)]
    while queue:
        cost, vertex = heapq.heappop(queue)
        if cost != costs[vertex]:
            continue
        if vertex in virtual:
            return cost
        for other, weight in adjacency[vertex]:
            if cost + weight < costs.get(other, float("inf")):
                costs[other] = cost + weight
                heapq.heappush(queue, (cost + weight, other))
    raise ValueError("no path to the boundary")


def r5_point(name, lane, logs: dict) -> dict:
    graph_path = Path(lane["graph"])
    graph_sha = common.sha256(graph_path)
    graph, virtual, adjacency = load_graph(graph_path)
    cases = {}
    for kind in ("zero", "nonzero"):
        modes = {}
        for mode in ("native", "qshell"):
            observations = []
            for repetition in range(REPETITIONS):
                lines = logs[f"{kind}-{mode}-{repetition}.log"].splitlines()
                sample = values(next(l for l in lines if l.startswith("R5_SERVICE_PL_PASS ")))
                if sample["cycles"] != sample["end"] - sample["start"] or sample["clock_ns"] != CLOCK_NS:
                    raise ValueError(f"{name}: inconsistent cycle count")
                if sample["nonzero"] != (kind == "nonzero"):
                    raise ValueError(f"{name}: wrong workload")
                correction = next(l for l in lines if l.startswith("CORRECTION "))
                if f"graph={graph_sha} " not in correction:
                    raise ValueError(f"{name}: firmware used a different graph")
                defects_text = re.search(r"defects=(\S+)", correction)[1]
                defects = [] if defects_text == "none" else [int(defects_text)]
                if bool(defects) != (kind == "nonzero") or set(defects) & virtual:
                    raise ValueError(f"{name}: unexpected defects {defects}")
                edges_text = correction.split("edges=")[1]
                edges = [int(v) for v in edges_text.split(",")] if edges_text else []
                parity, weight = set(), 0
                for e in edges:
                    edge = graph["weighted_edges"][e]
                    parity.symmetric_difference_update((edge["l"], edge["r"]))
                    weight += edge["w"]
                if parity - virtual != set(defects):
                    raise ValueError(f"{name}: correction does not reproduce the syndrome")
                optimum = boundary_distance(defects[0], virtual, adjacency) if defects else 0
                if weight != optimum:
                    raise ValueError(f"{name}: correction weight {weight} is not minimal ({optimum})")
                body = bytes.fromhex(next(l for l in lines if l.startswith("NATIVE_RESPONSE "))
                                     .split("hex=")[1])
                if body[:4] != b"MBR1" or body[8:40].hex() != graph_sha \
                        or int.from_bytes(body[40:42], "little") != len(edges) \
                        or int.from_bytes(body[42:44], "little") != sample["operations"]:
                    raise ValueError(f"{name}: malformed native response")
                observations.append((sample, body, edges, weight))
            if any(o != observations[0] for o in observations):
                raise ValueError(f"{name}: repetitions of {kind}/{mode} differ")
            modes[mode] = observations[0]
        native, qshell = modes["native"], modes["qshell"]
        if native[1:] != qshell[1:] or native[0]["operations"] != qshell[0]["operations"]:
            raise ValueError(f"{name}: native and wrapped decodes differ")
        if qshell[0]["request_bytes"] != native[0]["request_bytes"] + 48 or \
                qshell[0]["response_bytes"] != native[0]["response_bytes"] + 48:
            raise ValueError(f"{name}: wrapped records are not native + 48-byte QSH2 header")
        case = interval(native[0]["cycles"], qshell[0]["cycles"])
        case.update(operations=native[0]["operations"], correction_edges=native[2],
                    weight=native[3], native_response_hex=native[1].hex(),
                    native_request_bytes=native[0]["request_bytes"],
                    qshell_request_bytes=qshell[0]["request_bytes"],
                    native_response_bytes=native[0]["response_bytes"],
                    qshell_response_bytes=qshell[0]["response_bytes"])
        cases[kind] = case
    return {"cases": cases, "repetitions": REPETITIONS, "graph_sha256": graph_sha,
            "interface": "R5 service", "cpu_execution": "hosted firmware logic, not ARM instructions"}


# Comparison ----------------------------------------------------------------------

def reference_points(reference: Path) -> dict:
    points = {p["id"]: p for p in json.loads((reference / "figure7_latency.json").read_text())["points"]}
    for p in json.loads((reference / "figure7_r5_latency.json").read_text())["points"]:
        points[p["id"]] = p
    return points


def compare(points: dict, reference: dict) -> list[dict]:
    checks = []
    for name, point in points.items():
        paper = reference[name]
        if "hardware_tree_sha256" in paper:
            checks.append({"item": f"{name} RTL source digest", "regenerated": point["hardware_tree_sha256"],
                           "paper": paper["hardware_tree_sha256"],
                           "match": paper["hardware_tree_sha256"] == point["hardware_tree_sha256"]})
        else:  # R5 lanes: the recorded RTL source is a store path of the same derivation
            checks.append({"item": f"{name} RTL source", "regenerated": point["hardware_source_store_path"],
                           "paper": paper["hardware_source_store_path"],
                           "match": paper["hardware_source_store_path"] == point["hardware_source_store_path"]})
        for case, ref in paper["cases"].items():
            got = point["cases"].get(case)
            measured = [got["native_cycles"], got["qshell_cycles"]] if got else None
            expected = [ref["native_cycles"], ref["qshell_cycles"]]
            checks.append({"item": f"{name} {case} cycles (native, QShell)", "regenerated": measured,
                           "paper": expected, "match": measured == expected})
    return checks


def write_comparison(directory: Path, checks: list[dict], points: dict) -> None:
    common.write_json(directory / "comparison.json", checks)
    lines = ["# Fig. 7 latency vs. the submitted paper", "",
             f"{sum(c['match'] for c in checks)} of {len(checks)} compared values match exactly.", "",
             "Nonzero (plotted) case, 4 ns cycles:", "",
             "| Lane | Native | QShell | Added | Ratio |", "|---|---:|---:|---:|---:|"]
    for name, point in points.items():
        c = point["cases"]["nonzero"]
        lines.append(f"| {name} | {c['native_cycles']} ({c['native_ns']} ns) | "
                     f"{c['qshell_cycles']} ({c['qshell_ns']} ns) | {c['added_ns']} ns | "
                     f"{c['ratio']:.3f}× |")
    lines += ["", "| Item | Regenerated | Paper | Match |", "|---|---|---|---|"]
    for c in checks:
        lines.append(f"| {c['item']} | {c['regenerated']} | {c['paper']} | "
                     f"{'yes' if c['match'] else '**no**'} |")
    (directory / "comparison.md").write_text("\n".join(lines) + "\n")


# Main ----------------------------------------------------------------------------

def parse_args(argv=None):
    parser = argparse.ArgumentParser(prog="evaluate-latency", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, required=True,
                        help="run directory, e.g. /artifacts/evaluation-001")
    parser.add_argument("--lane", action="append",
                        help="run only this lane (repeatable; default: all eight)")
    parser.add_argument("--jobs", type=int, default=os.cpu_count() or 1,
                        help="parallel simulator processes (default: all cores)")
    return parser.parse_args(argv)


def main(argv=None) -> int:
    args = parse_args(argv)
    config = lanes_config()
    lanes = config["lanes"]
    selected = args.lane or list(lanes)
    unknown = sorted(set(selected) - set(lanes))
    if unknown:
        raise SystemExit(f"unknown lane(s) {unknown}; choose from {sorted(lanes)}")
    base = common.share()
    reference = reference_points(base / "reference")
    out = args.output / "latency"

    # Source identity first: every lane must simulate the submitted RTL.
    digests = {name: lanes[name].get("source_digest") for name in selected}
    for name in selected:
        recorded = reference[name].get("hardware_tree_sha256")
        if recorded is not None and digests[name] != recorded:
            raise SystemExit(f"{name}: model built from source {digests[name]}, submitted {recorded}")

    tasks = []
    for name in selected:
        lane, directory = lanes[name], out / "lanes" / name
        if lane["kind"] == "helios":
            tasks += helios_tasks(name, lane, directory)
        elif lane["kind"] == "micro":
            tasks += micro_tasks(name, lane, directory, config["host"])
        else:
            tasks += r5_tasks(name, lane, directory)
    print(f"evaluate-latency: {len(selected)} lanes, {len(tasks)} simulations, {args.jobs} in parallel")
    logs: dict[str, dict[str, str]] = {name: {} for name in selected}
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        futures = {pool.submit(run, command, log): (name, log) for name, _, command, log in tasks}
        for future in concurrent.futures.as_completed(futures):
            name, log = futures[future]
            logs[name][log.name] = future.result()
    builders = {"helios": helios_point, "micro": micro_point, "r5": r5_point}

    points = {}
    for name in selected:
        lane = lanes[name]
        point = {"id": name, "family": lane["family"], "board": lane["board"].replace("-R5", ""),
                 "distance": lane["distance"], "clock_ns": CLOCK_NS, "selected_case": "nonzero",
                 "simulator": "Verilator", "hardware_tree_sha256": digests[name],
                 "hardware_source_store_path": lane["source"],
                 "simulator_sha256": common.sha256(Path(lane["simulator"]))}
        if point["hardware_tree_sha256"] is None:
            del point["hardware_tree_sha256"]
        point.update(builders[lane["kind"]](name, lane, logs[name]))
        points[name] = point
        c = point["cases"]["nonzero"]
        print(f"  {name}: {c['native_cycles']} -> {c['qshell_cycles']} cycles "
              f"({c['native_ns']} -> {c['qshell_ns']} ns, {c['ratio']:.3f}x)")

    host_points = [p for n, p in points.items() if lanes[n]["kind"] != "r5"]
    r5_points = [p for n, p in points.items() if lanes[n]["kind"] == "r5"]
    common.write_json(out / "figure7_latency.json",
                      {"schema": "qshell.figure7-latency/1", "clock_ns": CLOCK_NS, "points": host_points})
    common.write_json(out / "figure7_r5_latency.json",
                      {"schema": "qshell.figure7-r5-interface/1", "points": r5_points})
    checks = compare(points, reference)
    write_comparison(out, checks, points)

    figure = None
    if set(selected) == set(lanes):
        import paper_plots  # loads fonts
        figures = args.output / "figures"
        figures.mkdir(parents=True, exist_ok=True)
        paper_plots.latency_breakdown({"points": host_points}, {"points": r5_points}, figures)
        figure = "qshell_latency_breakdown.pdf (Fig. 7)"
    common.write_metadata(args.output, "evaluate-latency", {
        "lanes": selected, "figure": figure,
        "simulators_sha256": {n: p["simulator_sha256"] for n, p in points.items()},
        "comparison": {"matching": sum(c["match"] for c in checks), "compared": len(checks)},
        "latency_sha256": common.file_hashes(out, ("*.json", "lanes/*/*.log"))})
    matching = sum(c["match"] for c in checks)
    print(f"  comparison with the paper: {matching}/{len(checks)} values match ({out / 'comparison.md'})")
    if figure:
        print(f"  drew {args.output / 'figures' / 'qshell_latency_breakdown.pdf'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
