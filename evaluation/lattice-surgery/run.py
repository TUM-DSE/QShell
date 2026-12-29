"""Run the lattice-surgery LER and latency sweep.

For every physical error rate: sample the corpus, decode every shot with the A72 MicroBlossom
binary (qemu-aarch64) against the Verilator accelerator generated for the program's decoding
graph, score the corrections against the truth and PyMatching, and model the A72 decode time.
Shots are decoded in independent shards; each shard simulates its own accelerator.

    run.py --out DIR --e2e .../microblossom-a72-sim-e2e --graph-tool .../microblossom_graph_from_initializer \
           --calibration a72-r02.json [--p 0.001 ...] [--shots 50000] [--shard-shots 12500] [--jobs 6] \
           [--cpus 40-51]

The accelerator simulation of each error rate is compiled once, alone and niced, into a cache
the shards of that error rate share (the Verilator build runs one compiler per machine CPU).
The shards then run niced and pinned to their own CPUs (``--cpus`` split evenly over ``--jobs``).
"""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import queue
import subprocess
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
PAPER_P = (1e-4, 3e-4, 1e-3, 2e-3, 3e-3, 5e-3, 1e-2)


def python(*args: str) -> None:
    subprocess.run([sys.executable, "-E", "-s", *args], check=True, cwd=HERE)


def prepare(point: Path, p: float, shots: int, seed: int, graph_tool: str) -> None:
    if not (point / "inputs/manifest.json").exists():
        python(
            "experiment.py",
            "generate",
            "--out",
            str(point),
            "--p",
            repr(p),
            "--shots",
            str(shots),
            "--seed",
            str(seed),
        )
    if not (point / "reference.json").exists():
        python(
            "experiment.py",
            "reference",
            "--corpus",
            str(point),
            "--out",
            str(point / "reference.json"),
        )
    decoder = point / "decoder"
    decoder.mkdir(exist_ok=True)
    if not (decoder / "graph.json").exists():
        subprocess.run(
            [
                graph_tool,
                str(point / "inputs/initializer.json"),
                str(decoder / "graph.json"),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
        )


def shards(point: Path, shard_shots: int) -> list[tuple[Path, int, int]]:
    detectors = np.load(point / "inputs/detectors.npy", allow_pickle=False)
    out = []
    for start in range(0, len(detectors), shard_shots):
        stop = min(start + shard_shots, len(detectors))
        directory = point / "decoder" / f"shard-{start:06d}"
        directory.mkdir(exist_ok=True)
        words = []
        for row in detectors[start:stop]:
            words.extend(np.flatnonzero(row).tolist())
            words.append(0xFFFFFFFF)
        cases = directory / "cases.defects"
        data = np.asarray(words, dtype="<u4").tobytes()
        if not cases.exists() or cases.read_bytes() != data:
            cases.write_bytes(data)
        out.append((directory, start, stop))
    return out


def e2e_command(e2e: str, graph: Path, cases: Path, work: Path) -> list[str]:
    return [
        e2e,
        "--skip-contract",
        "--decode-graph",
        str(graph),
        "--cases-file",
        str(cases),
        "--repeat",
        "1",
        "--cycle-trace",
        "--corrections",
        "--workdir",
        str(work),
        "--timeout",
        "172800",
    ]


def environment(point: Path) -> dict:
    return {
        **os.environ,
        "MICROBLOSSOM_SIM_CACHE": str(point / "decoder" / "sim-cache"),
    }


def warm(e2e: str, point: Path) -> None:
    """Compile the accelerator simulation once by decoding the first shot."""
    decoder = point / "decoder"
    if (decoder / "sim-cache").exists() and any((decoder / "sim-cache").iterdir()):
        return
    first = decoder / "warm"
    first.mkdir(exist_ok=True)
    words = np.fromfile(decoder / "shard-000000" / "cases.defects", dtype="<u4")
    end = int(np.flatnonzero(words == 0xFFFFFFFF)[0]) + 1
    words[:end].tofile(first / "cases.defects")
    subprocess.run(["rm", "-rf", str(first / "a72")], check=True)
    with open(first / "e2e.log", "w") as log:
        subprocess.run(
            [
                "nice",
                "-n",
                "19",
                *e2e_command(
                    e2e, decoder / "graph.json", first / "cases.defects", first / "a72"
                ),
            ],
            check=True,
            stdout=log,
            stderr=subprocess.STDOUT,
            env=environment(point),
        )


def decode(e2e: str, directory: Path, cpus: "queue.Queue[str]") -> Path:
    work = directory / "a72"
    done = work / "corrections.jsonl"
    if done.exists():
        return work
    if work.exists():
        subprocess.run(["rm", "-rf", str(work)], check=True)
    graph = directory.parent / "graph.json"
    cpu_set = cpus.get()
    try:
        with open(directory / "e2e.log", "w") as log:
            subprocess.run(
                [
                    "nice",
                    "-n",
                    "10",
                    "taskset",
                    "-c",
                    cpu_set,
                    *e2e_command(e2e, graph, directory / "cases.defects", work),
                ],
                check=True,
                stdout=log,
                stderr=subprocess.STDOUT,
                env=environment(directory.parent.parent),
            )
    finally:
        cpus.put(cpu_set)
    return work


def merge(point: Path, parts: list[tuple[Path, int, int]]) -> None:
    lines = []
    for directory, start, stop in parts:
        shard = [
            json.loads(line)
            for line in (directory / "a72/corrections.jsonl").read_text().splitlines()
        ]
        if [x["index"] for x in shard] != list(range(stop - start)):
            raise ValueError(f"{directory}: incomplete corrections")
        for x in shard:
            x["index"] += start
            lines.append(json.dumps(x, sort_keys=True))
    (point / "corrections.jsonl").write_text("\n".join(lines) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--e2e", required=True)
    parser.add_argument("--graph-tool", required=True)
    parser.add_argument("--calibration", type=Path, required=True)
    parser.add_argument("--p", type=float, nargs="+", default=list(PAPER_P))
    parser.add_argument("--shots", type=int, default=50000)
    parser.add_argument("--shard-shots", type=int, default=12500)
    parser.add_argument("--seed", type=int, default=20261222)
    parser.add_argument("--jobs", type=int, default=6)
    parser.add_argument(
        "--cpus", default="40-51", help="CPU range shared out among the jobs"
    )
    args = parser.parse_args()

    points = {}
    for p in args.p:
        point = args.out / f"p{p:.0e}"
        # The seed depends only on p, so any subset of the sweep samples the same corpora.
        prepare(point, p, args.shots, args.seed + round(p * 1e6), args.graph_tool)
        points[p] = (point, shards(point, args.shard_shots))
    # Largest error rates first: their shards take longest.
    work = [(p, d) for p in sorted(points, reverse=True) for d, _, _ in points[p][1]]
    for p in sorted(points, reverse=True):
        warm(args.e2e, points[p][0])
        print(f"compiled p={p:g}", flush=True)
    first, last = (int(x) for x in args.cpus.split("-"))
    per_job = (last - first + 1) // args.jobs
    if per_job < 1:
        raise ValueError("fewer CPUs than jobs")
    cpus: queue.Queue[str] = queue.Queue()
    for job in range(args.jobs):
        cpus.put(f"{first + job * per_job}-{first + (job + 1) * per_job - 1}")
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        futures = {pool.submit(decode, args.e2e, d, cpus): (p, d) for p, d in work}
        for future in concurrent.futures.as_completed(futures):
            p, d = futures[future]
            future.result()
            print(f"decoded p={p:g} {d.name}", flush=True)
    for p, (point, parts) in sorted(points.items()):
        merge(point, parts)
        python(
            "experiment.py",
            "score",
            "--corpus",
            str(point),
            "--corrections",
            str(point / "corrections.jsonl"),
            "--reference",
            str(point / "reference.json"),
            "--out",
            str(point / "score.json"),
        )
        logs = [str(d / "a72/decode.a72.log") for d, _, _ in parts]
        cycles = [str(d / "a72/decode.cycles") for d, _, _ in parts]
        python(
            "latency.py",
            "model",
            "--calibration",
            str(args.calibration),
            "--a72-log",
            *logs,
            "--cycles",
            *cycles,
            "--out",
            str(point / "latency.csv"),
        )
        print(f"scored p={p:g}", flush=True)


if __name__ == "__main__":
    main()
