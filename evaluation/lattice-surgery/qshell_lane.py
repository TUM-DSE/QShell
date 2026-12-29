"""Decode lattice-surgery shots through the QShell service RTL, in the style of Fig. 7.

The Fig. 7 MicroBlossom bench (``qshell-lane/micro_top.sv``, ``micro_bridge.cpp``) simulates the
native MBQ1 core and the QShell (QSH2) application side by side on the same accelerator RTL and
feeds both the same command stream from the host primal. It counts the 4 ns cycles of each path
from the first BeginJob handshake to the final EndJob response; CPU time is excluded (the clocks
stop while the primal computes). Here the accelerator RTL is generated for the program's decoding
graph and every shot runs as one job.

    build  generate the accelerator for GRAPH.json and compile the bench
    run    decode shots of a corpus; one JSON line per shot with both cycle counts and the correction
    score  LER of the decoded shots, and their agreement with the A72 run on the same shots
"""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import os
import queue
import re
import shutil
import subprocess
from pathlib import Path

import numpy as np

from experiment import (
    corrections_to_observables,
    load_corpus,
    load_truth,
    rates,
    digest,
)

HERE = Path(__file__).resolve().parent
QSHELL_RTL = (
    "microblossom_qshell_frontend.sv",
    "microblossom_qshell_core.sv",
    "microblossom_qshell_clock_div2.sv",
    "microblossom_qshell_envelope.sv",
    "microblossom_qshell_application.sv",
    "microblossom_schema.svh",
)


def build(args: argparse.Namespace) -> None:
    out = args.out
    rtl = out / "rtl"
    rtl.mkdir(parents=True, exist_ok=False)
    graph_sha = hashlib.sha256(args.graph.read_bytes()).hexdigest()
    # Accelerator configuration of MicroBlossom's QShell applications (64-bit AXI4, clock/2).
    subprocess.run(
        [
            "java",
            "-Xmx16G",
            "-cp",
            str(args.jar),
            "microblossom.MicroBlossomBusGenerator",
            "--graph",
            str(args.graph),
            "--output-dir",
            str(rtl),
            "--bus-type",
            "Axi4",
            "--language-hdl",
            "verilog",
            "--base-address",
            "0",
            "--broadcast-delay",
            "0",
            "--convergecast-delay",
            "1",
            "--max-growable-pipeline-latency",
            "0",
            "--context-depth",
            "1",
            "--conflict-channels",
            "1",
            "--clock-divide-by",
            "2",
        ],
        check=True,
        cwd=out,
        stdout=subprocess.DEVNULL,
    )
    for name in QSHELL_RTL:
        shutil.copy(args.qshell_rtl / name, rtl / name)
    shutil.copy(args.abi, rtl / "qshell_abi_generated.svh")
    graph_id = bytes.fromhex(graph_sha)[::-1].hex()
    (out / "graph.svh").write_text(
        f"localparam logic [255:0] GRAPH_ID = 256'h{graph_id};\n"
    )
    sources = sorted(str(p) for p in rtl.glob("*.sv")) + [
        str(rtl / "MicroBlossomBus.v")
    ]
    with open(out / "compile.log", "w") as log:
        subprocess.run(
            [
                "verilator",
                "--cc",
                "--exe",
                "--build",
                "-j",
                str(args.build_jobs),
                "--assert",
                "--top-module",
                "tb",
                "-Wno-fatal",
                "-DMICROBLOSSOM_SIM_CLOCK_DIVIDER",
                "-DMICROBLOSSOM_VERSAL_HBM",
                f"-I{rtl}",
                f"-I{out}",
                "--Mdir",
                str(out / "obj_dir"),
                str(HERE / "qshell-lane/micro_top.sv"),
                *sources,
                str(HERE / "qshell-lane/micro_bridge.cpp"),
            ],
            check=True,
            stdout=log,
            stderr=subprocess.STDOUT,
        )
    (out / "bench.json").write_text(
        json.dumps(
            {
                "graph": str(args.graph),
                "graph_sha256": graph_sha,
                "bridge": str(out / "obj_dir/Vtb"),
                "jar_sha256": digest(args.jar),
                "verilator": subprocess.run(
                    ["verilator", "--version"], capture_output=True, text=True
                ).stdout.strip(),
            },
            indent=1,
        )
        + "\n"
    )


def values(line: str) -> dict:
    return {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", line)}


def decode_one(
    bench: dict, decoder: str, cases: Path, index: int, cpus: "queue.Queue[str]"
) -> dict:
    cpu = cpus.get()
    try:
        proc = subprocess.run(
            [
                "nice",
                "-n",
                "10",
                "taskset",
                "-c",
                cpu,
                decoder,
                "--graph",
                bench["graph"],
                "--graph-sha256",
                bench["graph_sha256"],
                "--bridge",
                bench["bridge"],
                "--cases",
                str(cases),
                "--index",
                str(index),
            ],
            capture_output=True,
            text=True,
        )
    finally:
        cpus.put(cpu)
    if proc.returncode != 0:
        raise RuntimeError(f"shot {index}: {proc.stderr[-2000:]}")
    result = json.loads(
        next(
            l for l in proc.stdout.splitlines() if l.startswith("QSHELL_BENCH_DECODE ")
        ).split(" ", 1)[1]
    )
    passes = [
        values(l)
        for l in proc.stderr.splitlines()
        if l.startswith("MICRO_MATCHED_WORKLOAD_PASS ")
    ]
    if len(passes) != 1 or passes[0]["responses_equal"] != 1:
        raise RuntimeError(f"shot {index}: no matched native/QShell workload")
    sample = passes[0]
    if sample["commands"] != result["operations"] + 2:
        raise RuntimeError(f"shot {index}: command count disagrees with the primal")
    return {
        **result,
        "commands": sample["commands"],
        "native_cycles": sample["native_cycles"],
        "qshell_cycles": sample["qshell_cycles"],
        "overhead_cycles": sample["overhead_cycles"],
    }


def run(args: argparse.Namespace) -> None:
    bench = json.loads((args.bench / "bench.json").read_text())
    manifest, detectors = load_corpus(args.corpus)
    graph_sha = hashlib.sha256(Path(bench["graph"]).read_bytes()).hexdigest()
    if (
        graph_sha
        != hashlib.sha256((args.corpus / "decoder/graph.json").read_bytes()).hexdigest()
    ):
        raise ValueError("bench accelerator was built for another graph")
    cases = args.corpus / "inputs/cases.defects"
    indices = list(range(min(args.shots, manifest["shots"])))
    first, last = (int(x) for x in args.cpus.split("-"))
    cpus: queue.Queue[str] = queue.Queue()
    for cpu in range(first, last + 1):
        cpus.put(str(cpu))
    done = {}
    if args.out.exists():
        for line in args.out.read_text().splitlines():
            row = json.loads(line)
            done[row["index"]] = row
    todo = [i for i in indices if i not in done]
    with (
        open(args.out, "a") as out,
        concurrent.futures.ThreadPoolExecutor(max_workers=last - first + 1) as pool,
    ):
        for row in pool.map(
            lambda i: decode_one(bench, args.decoder, cases, i, cpus), todo
        ):
            out.write(json.dumps(row, sort_keys=True) + "\n")
            out.flush()


def score(args: argparse.Namespace) -> None:
    manifest, detectors = load_corpus(args.corpus)
    identity = digest(args.corpus / "inputs/manifest.json")
    truth = load_truth(args.corpus, identity)
    graph = json.loads((args.corpus / "inputs/initializer.json").read_text())
    rows = sorted(
        (json.loads(l) for l in args.shots.read_text().splitlines()),
        key=lambda r: r["index"],
    )
    n = len(rows)
    if [r["index"] for r in rows] != list(range(n)):
        raise ValueError("QShell-lane shots must be the first N shots of the corpus")
    predicted = corrections_to_observables(graph, detectors[:n], rows, "correction")
    a72 = [
        json.loads(l)
        for l in (args.corpus / "corrections.jsonl").read_text().splitlines()
    ][:n]
    a72_predicted = corrections_to_observables(graph, detectors[:n], a72, "correction")
    native = np.array([r["native_cycles"] for r in rows])
    qshell = np.array([r["qshell_cycles"] for r in rows])
    pct = lambda a, q: float(np.percentile(a, q, method="inverted_cdf"))  # noqa: E731
    result = {
        "schema": "qshell.lattice-surgery.qshell-lane/1",
        "input_manifest_sha256": identity,
        "shots_sha256": digest(args.shots),
        "p": manifest["p"],
        "shots": n,
        "ler": rates(predicted, truth[:n]),
        "a72_ler_same_shots": rates(a72_predicted, truth[:n]),
        "weight_equal_to_a72": int(
            sum(r["weight"] == a["correction_weight"] for r, a in zip(rows, a72))
        ),
        "observables_equal_to_a72": int(
            np.all(predicted == a72_predicted, axis=1).sum()
        ),
        "cycles": {
            "native_p50": pct(native, 50),
            "native_p99": pct(native, 99),
            "native_mean": float(native.mean()),
            "qshell_p50": pct(qshell, 50),
            "qshell_p99": pct(qshell, 99),
            "qshell_mean": float(qshell.mean()),
            "overhead_p50": pct(qshell - native, 50),
            "overhead_p99": pct(qshell - native, 99),
            "overhead_mean": float((qshell - native).mean()),
            "commands_mean": float(np.mean([r["commands"] for r in rows])),
            "clock_ns": 4,
        },
        "measurement": "FPGA-side cycles of the host-driven MBQ1 command sequence, first BeginJob to final "
        "EndJob; CPU and PCIe time excluded",
    }
    args.out.write_text(json.dumps(result, indent=1) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    commands = parser.add_subparsers(dest="command", required=True)
    b = commands.add_parser("build")
    b.add_argument("--graph", type=Path, required=True)
    env = os.environ.get
    b.add_argument(
        "--jar",
        type=Path,
        default=env("QSHELL_LANE_JAR"),
        required=not env("QSHELL_LANE_JAR"),
    )
    b.add_argument(
        "--qshell-rtl",
        type=Path,
        default=env("QSHELL_LANE_RTL"),
        required=not env("QSHELL_LANE_RTL"),
        help="MicroBlossom src/qshell/rtl",
    )
    b.add_argument(
        "--abi",
        type=Path,
        default=env("QSHELL_LANE_ABI"),
        required=not env("QSHELL_LANE_ABI"),
        help="QShell qshell_abi_generated.svh",
    )
    b.add_argument("--build-jobs", type=int, default=8)
    b.add_argument("--out", type=Path, required=True)
    r = commands.add_parser("run")
    r.add_argument("--bench", type=Path, required=True)
    r.add_argument(
        "--decoder",
        default=env("QSHELL_LANE_DECODER"),
        required=not env("QSHELL_LANE_DECODER"),
        help="microblossom_qshell_bench_decode",
    )
    r.add_argument("--corpus", type=Path, required=True)
    r.add_argument("--shots", type=int, required=True)
    r.add_argument("--cpus", default="52-55")
    r.add_argument("--out", type=Path, required=True)
    s = commands.add_parser("score")
    s.add_argument("--corpus", type=Path, required=True)
    s.add_argument("--shots", type=Path, required=True)
    s.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    {"build": build, "run": run, "score": score}[args.command](args)


if __name__ == "__main__":
    main()
