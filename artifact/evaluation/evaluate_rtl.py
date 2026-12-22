"""Decode SI1000 syndrome sets with the Verilator model of Helios d=9.

For each physical error rate the command
  1. generates a rotated surface-code memory-Z circuit (d=9, nine rounds) with
     Stim 1.16 and applies qLDPC 0.3.3's SI1000 noise model, then samples shots
     with a fixed seed (si1000_experiment.py);
  2. encodes every shot as a native Helios request (finite_memory_codec.py);
  3. runs the Verilator model in independent shards of up to 1,000 shots;
  4. checks that every correction reproduces its shot's syndrome and writes the
     predicted logical observable and the Helios kernel cycle counter per shot;
  5. scores the decoder-only logical error rate with a 95% Wilson interval.

The zero syndrome and all 1,945 elementary errors of the d=9 graph are decoded
once as a gate before the sampled shots. Completed shards are reused when the
command is run again with the same output directory.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import sys
import time

import artifact_common as common
import finite_memory_codec as codec
import si1000_experiment

DISTANCE = 9
SHARD_SIZE = 1000
SHARD_TIMEOUT_S = 3600


def parse_args(argv=None):
    parser = argparse.ArgumentParser(prog="evaluate-rtl", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, required=True,
                        help="run directory, e.g. /artifacts/evaluation-001")
    parser.add_argument("--p", dest="rates", action="append", choices=common.RATES,
                        help="physical error rate (repeatable; default: all seven)")
    parser.add_argument("--limit", type=int, default=common.SHOTS,
                        help=f"shots per error rate (default {common.SHOTS})")
    parser.add_argument("--jobs", type=int, default=os.cpu_count() or 1,
                        help="parallel simulator processes (default: all cores)")
    parser.add_argument("--skip-elementary", action="store_true",
                        help="do not decode the elementary-error gate")
    return parser.parse_args(argv)


def simulate(directory: Path, timeout: int = SHARD_TIMEOUT_S) -> None:
    with (directory / "simulation.log").open("w") as log:
        subprocess.run([common.helios_sim(), f"+input={directory}/requests.txt",
                        f"+output={directory}/responses.txt"],
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=timeout)


def counters(directory: Path) -> list[int]:
    values = []
    for index, line in enumerate((directory / "responses.txt").read_text().splitlines()):
        number, encoded = line.split()
        if int(number) != index:
            raise ValueError(f"{directory}: response order mismatch")
        value = int.from_bytes(bytes.fromhex(encoded)[1:3], "big")
        if value <= 0:
            raise ValueError(f"{directory}: missing kernel counter")
        values.append(value)
    return values


def run_shard(shard: Path) -> dict:
    receipt = shard / "shard.json"
    if receipt.exists():
        return json.loads(receipt.read_text())
    started = time.monotonic()
    simulate(shard)
    predictions = shard / "predictions.json"
    codec.validate(shard, predictions)
    result = json.loads(predictions.read_text())
    result = {"offset": json.loads((shard / "metadata.json").read_text())["shard_offset"],
              "predicted_observables": [row[0] for row in result["predicted_observables"]],
              "kernel_cycles": counters(shard),
              "input_manifest_sha256": result["input_manifest_sha256"],
              "seconds": round(time.monotonic() - started, 1)}
    if len(result["kernel_cycles"]) != len(result["predicted_observables"]):
        raise ValueError(f"{shard}: counter/prediction count mismatch")
    common.write_json(receipt, result)
    return result


def prepare_point(output: Path, p: str, shots: int) -> tuple[Path, list[Path]]:
    point = output / "rtl" / f"p{p}"
    corpus = point / "corpus"
    native = point / "native"
    if not (corpus / "truth/manifest.json").exists():
        if corpus.exists():
            raise SystemExit(f"{corpus} is incomplete; remove it and rerun")
        si1000_experiment.generate(corpus, DISTANCE, float(p), shots, common.SEEDS[p])
    manifest = json.loads((corpus / "inputs/manifest.json").read_text())
    if manifest["shots"] != shots:
        raise SystemExit(f"{corpus} has {manifest['shots']} shots, not {shots}; "
                         "use a new --output directory")
    if not (native / "metadata.json").exists():
        codec.prepare(native, corpus, DISTANCE)
    meta = json.loads((native / "metadata.json").read_text())
    elementary = len(meta["goldens"])
    masks = meta["masks"][elementary:]
    requests = (native / "requests.txt").read_text().splitlines()[1 + elementary:]
    if len(masks) != shots or len(requests) != shots:
        raise ValueError("wrong shot count after encoding")
    shards = []
    for offset in range(0, shots, SHARD_SIZE):
        count = min(SHARD_SIZE, shots - offset)
        shard = point / "shards" / f"shard-{offset:05d}"
        if not (shard / "requests.txt").exists():
            shard.mkdir(parents=True, exist_ok=True)
            subset = dict(meta, goldens=[], masks=masks[offset:offset + count],
                          shard_offset=offset, shard_count=count)
            subset.pop("detector_to_bit", None)
            common.write_json(shard / "metadata.json", subset)
            (shard / "requests.txt").write_text(
                f"{count}\n" + "\n".join(requests[offset:offset + count]) + "\n")
        shards.append(shard)
    return point, shards


GATE_CHUNK = 250


def prepare_gate(output: Path) -> list[Path]:
    """Zero syndrome plus every elementary error of the d=9 graph, in chunks."""
    gate = output / "rtl" / "elementary-gate"
    full = gate / "all"
    if not (full / "metadata.json").exists():
        codec.prepare(full, None, DISTANCE)
    meta = json.loads((full / "metadata.json").read_text())
    requests = (full / "requests.txt").read_text().splitlines()[1:]
    chunks = []
    for offset in range(0, len(meta["goldens"]), GATE_CHUNK):
        chunk = gate / f"chunk-{offset:04d}"
        goldens = meta["goldens"][offset:offset + GATE_CHUNK]
        if not (chunk / "requests.txt").exists():
            chunk.mkdir(parents=True, exist_ok=True)
            common.write_json(chunk / "metadata.json", dict(
                meta, goldens=goldens, masks=meta["masks"][offset:offset + len(goldens)]))
            (chunk / "requests.txt").write_text(
                f"{len(goldens)}\n" + "\n".join(requests[offset:offset + len(goldens)]) + "\n")
        chunks.append(chunk)
    return chunks


def run_gate_chunk(chunk: Path) -> int:
    receipt = chunk / "chunk.json"
    if receipt.exists():
        return json.loads(receipt.read_text())["cases"]
    simulate(chunk)
    codec.validate(chunk)
    cases = len(json.loads((chunk / "metadata.json").read_text())["goldens"])
    common.write_json(receipt, {"cases": cases, "passed": True})
    return cases


def finish_point(point: Path, p: str, results: list[dict]) -> dict:
    corpus = point / "corpus"
    identity = common.sha256(corpus / "inputs/manifest.json")
    predicted, cycles = [], []
    for expected, shard in zip(range(0, 10**9, SHARD_SIZE), sorted(results, key=lambda r: r["offset"])):
        if shard["offset"] != expected or shard["input_manifest_sha256"] != identity:
            raise ValueError(f"p={p}: shard order or identity mismatch")
        predicted.extend(shard["predicted_observables"])
        cycles.extend(shard["kernel_cycles"])
    predictions = point / "predictions.json"
    common.write_json(predictions, {
        "schema": "qshell.si1000.predictions/1",
        "decoder": "helios-finite-memory-d9-verilog",
        "input_manifest_sha256": identity,
        "predicted_observables": [[v] for v in predicted],
        "weights": "uniform two; SI1000 likelihoods not used",
        "verification": "elementary gate; every shot's correction reproduces its syndrome",
    })
    common.write_json(point / "kernel_cycles.json",
                      {"input_manifest_sha256": identity, "clock_ns": 4, "kernel_cycles": cycles})
    score = si1000_experiment.score(corpus, predictions, point / "score.json")
    return score


def main(argv=None) -> int:
    args = parse_args(argv)
    rates = args.rates or list(common.RATES)
    if args.limit < 1 or args.limit > common.SHOTS:
        raise SystemExit(f"--limit must be in 1..{common.SHOTS}")
    output = args.output
    output.mkdir(parents=True, exist_ok=True)
    started = time.time()
    print(f"evaluate-rtl: {len(rates)} error rate(s), {args.limit} shots each, "
          f"{args.jobs} parallel simulator(s), output {output}", flush=True)
    plan = []
    for p in rates:
        point, shards = prepare_point(output, p, args.limit)
        plan.append((p, point, shards))
        print(f"  p={p}: syndromes generated, {len(shards)} shard(s)", flush=True)
    failures = []
    results: dict[str, list[dict]] = {p: [] for p in rates}
    gate_chunks = [] if args.skip_elementary else prepare_gate(output)
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        gate = [pool.submit(run_gate_chunk, chunk) for chunk in gate_chunks]
        futures = {pool.submit(run_shard, shard): (p, shard)
                   for p, _, shards in plan for shard in shards}
        done = 0
        for future in concurrent.futures.as_completed(futures):
            p, shard = futures[future]
            done += 1
            try:
                results[p].append(future.result())
                print(f"  [{done}/{len(futures)}] p={p} {shard.name} ok", flush=True)
            except Exception as error:  # report every failing shard
                failures.append(f"p={p} {shard.name}: {error}")
                print(f"  [{done}/{len(futures)}] p={p} {shard.name} FAILED: {error}",
                      file=sys.stderr, flush=True)
        if gate:
            try:
                cases = sum(future.result() for future in gate)
                common.write_json(output / "rtl" / "elementary-gate" / "gate.json",
                                  {"cases": cases, "passed": True})
                print(f"  elementary gate: zero syndrome and {cases - 1} elementary errors PASS",
                      flush=True)
            except Exception as error:
                failures.append(f"elementary gate: {error}")
                print(f"  elementary gate FAILED: {error}", file=sys.stderr, flush=True)
    summary = {}
    for p, point, shards in plan:
        if len(results[p]) != len(shards):
            continue
        score = finish_point(point, p, results[p])
        summary[p] = {"shots": score["shots"], "logical_failures": score["logical_failures"],
                      "ler_per_shot": score["logical_error_rate_per_shot"],
                      "input_manifest_sha256": score["input_manifest_sha256"]}
        print(f"  p={p}: {score['logical_failures']}/{score['shots']} logical failures", flush=True)
    common.write_metadata(output, "evaluate-rtl", {
        "rates": rates, "shots_per_rate": args.limit, "seeds": {p: common.SEEDS[p] for p in rates},
        "elementary_gate": not args.skip_elementary, "jobs": args.jobs,
        "wall_clock_seconds": round(time.time() - started, 1),
        "results": summary, "failures": failures})
    if failures:
        print(f"evaluate-rtl: {len(failures)} failure(s)", file=sys.stderr)
        return 1
    print(f"evaluate-rtl: all {sum(len(s) for _, _, s in plan)} shard(s) returned corrections "
          f"({round(time.time() - started)} s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
