"""Check a hardware windowed-decoding run against its Verilator reference.

`windowed_decoding.py --export DIR` writes, per mode (whole, forward,
noforward), the window payloads of every shot, the records of the software
shell model with the Helios RTL decoder (software.jsonl, every shot) and, for
the shots run through the resident QShell RTL, the applied records and frame
word that run returned (rtl.jsonl). `qshell windowed-replay` writes the same
per shot from the board. Every hardware shot must equal both references byte
for byte: the applied pauli_frame_xor records (observable flip and residual
words) and the frame's X word. The report gives the logical error rate of
each mode with Wilson intervals, paired comparisons, and the shell's latency
banks per window.

    compare_hardware.py --export DIR --mode MODE=RUN.jsonl ... [--output report.json]

Standard library only, so it runs with any Python 3 on the test host.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from pathlib import Path

MODES = ("whole", "forward", "noforward")


def read_jsonl(path: Path) -> list[dict]:
    with path.open() as lines:
        return [json.loads(line) for line in lines if line.strip()]


def wilson(failures: int, shots: int, z: float = 1.959963984540054) -> list[float]:
    if shots == 0:
        return [0.0, 1.0]
    phat = failures / shots
    denominator = 1 + z * z / shots
    centre = (phat + z * z / (2 * shots)) / denominator
    half = (
        z
        * math.sqrt(phat * (1 - phat) / shots + z * z / (4 * shots * shots))
        / denominator
    )
    return [max(0.0, centre - half), min(1.0, centre + half)]


def mcnemar(a: list[int], b: list[int], truth: list[int]) -> dict:
    a_only = sum(x == t and y != t for x, y, t in zip(a, b, truth))
    b_only = sum(y == t and x != t for x, y, t in zip(a, b, truth))
    n = a_only + b_only
    tail = (
        sum(math.comb(n, k) for k in range(min(a_only, b_only) + 1)) / 2**n
        if n
        else 1.0
    )
    return {
        "first_only_correct": a_only,
        "second_only_correct": b_only,
        "p_value": min(1.0, 2 * tail),
    }


def percentile(values: list[float], q: float) -> float:
    ordered = sorted(values)
    if not ordered:
        return float("nan")
    position = (len(ordered) - 1) * q / 100
    low = math.floor(position)
    high = math.ceil(position)
    return ordered[low] + (ordered[high] - ordered[low]) * (position - low)


def compare(reference: list[dict], run: list[dict]) -> dict:
    """Shots of `run` that differ from `reference` (same shot index)."""
    mismatches = []
    for expected, observed in zip(reference, run):
        if (
            expected["frame_x"] != observed["frame_x"]
            or expected["corrections"] != observed["corrections"]
        ):
            mismatches.append(observed["shot"])
    return {
        "shots": min(len(reference), len(run)),
        "mismatched_shots": len(mismatches),
        "first_mismatches": mismatches[:5],
    }


def empty_commit(record_hex: str) -> bool:
    """A pauli_frame_xor record without frame entries or residual words."""
    record = bytes.fromhex(record_hex)
    return (
        len(record) == 56
        and int.from_bytes(record[12:16], "little") == 8
        and int.from_bytes(record[24:28], "little") == 0x00030001
        and record[52:56] == bytes(4)
    )


def latency(run: list[dict]) -> dict:
    """Shell latency banks summed over the run, per sample (window), in shell
    cycles (4 ns); host time per shot in ns."""
    result = {}
    for bank in ("dispatch", "queue", "return", "service"):
        samples = sum(shot[bank][0] for shot in run)
        cycles = sum(shot[bank][1] for shot in run)
        result[f"{bank}_cycles_per_window"] = cycles / samples if samples else None
        result[f"{bank}_samples"] = samples
    for bank in ("dispatch", "queue", "return", "service"):
        per_shot = [shot[bank][1] / shot[bank][0] for shot in run if shot[bank][0]]
        result[f"{bank}_cycles_per_window_shot_p50"] = percentile(per_shot, 50)
        result[f"{bank}_cycles_per_window_shot_p99"] = percentile(per_shot, 99)
    host = [shot["host_ns"] for shot in run]
    result["host_ns_per_shot_p50"] = percentile(host, 50)
    result["host_ns_per_shot_p99"] = percentile(host, 99)
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--export", type=Path, required=True)
    parser.add_argument(
        "--mode",
        action="append",
        default=[],
        metavar="MODE=RUN",
        help="hardware output of qshell windowed-replay for a mode",
    )
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()

    truth = [int(line) for line in (args.export / "truth.txt").read_text().split()]
    runs = {}
    drains = {}
    serial = {}
    paced = {}
    for item in args.mode:
        mode, _, path = item.partition("=")
        if mode not in MODES:
            parser.error(f"unknown mode {mode}")
        lines = read_jsonl(Path(path))
        runs[mode] = [line for line in lines if "shot" in line]
        serial[mode] = any(
            line.get("kind") == "setup" and line.get("serial") for line in lines
        )
        paced[mode] = any(
            line.get("kind") == "setup" and line.get("paced_sends") for line in lines
        )
        drains[mode] = [line for line in lines if line.get("kind") == "drain"]

    report: dict = {"modes": {}, "paired": {}, "byte_exact": True}
    predictions = {}
    for mode, run in runs.items():
        software = read_jsonl(args.export / mode / "software.jsonl")
        rtl_path = args.export / mode / "rtl.jsonl"
        rtl = read_jsonl(rtl_path) if rtl_path.exists() else []
        if any(shot["shot"] != index for index, shot in enumerate(run)):
            raise SystemExit(f"{mode}: hardware shots are not numbered from 0")
        shots = len(run)
        versus_software = compare(software, run)
        versus_rtl = compare(rtl, run)
        # The run ends with single-beat empty commits that complete the
        # outstanding host receives; the frame must be unchanged by them.
        drained = [record for line in drains[mode] for record in line["corrections"]]
        drain_ok = all(empty_commit(record) for record in drained) and all(
            line["frame_x"] == 0 for line in drains[mode]
        )
        exact = (
            versus_software["mismatched_shots"] == 0
            and versus_rtl["mismatched_shots"] == 0
            and shots <= len(software)
            and drain_ok
        )
        report["byte_exact"] &= exact
        predicted = [shot["frame_x"] & 1 for shot in run]
        predictions[mode] = predicted
        failures = sum(p != t for p, t in zip(predicted, truth))
        report["modes"][mode] = {
            "shots": shots,
            "byte_exact": exact,
            "versus_software_model": versus_software,
            "versus_qshell_rtl": versus_rtl,
            "drain_empty_commits": len(drained),
            "drain_ok": drain_ok,
            "failures": failures,
            "ler": failures / shots if shots else None,
            "wilson95": wilson(failures, shots),
            "latency": latency(run),
            # Serial runs wait for each correction before sending the next
            # window: their host time includes one host round trip per window.
            "serial": serial[mode],
            # Paced runs send each window as its own host read after a pause.
            "paced_sends": paced[mode],
            "host_time_comparable": not (serial[mode] or paced[mode]),
        }
    for first, second in (("whole", "forward"), ("whole", "noforward")):
        if first in predictions and second in predictions:
            count = min(len(predictions[first]), len(predictions[second]))
            report["paired"][f"{first}_vs_{second}"] = mcnemar(
                predictions[first][:count], predictions[second][:count], truth[:count]
            )
    text = json.dumps(report, indent=2)
    print(text)
    if args.output:
        args.output.write_text(text + "\n")
    return 0 if report["byte_exact"] else 1


if __name__ == "__main__":
    sys.exit(main())
