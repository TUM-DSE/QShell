"""Generate a rotated surface-code memory-Z SI1000 corpus with Stim and qLDPC.

Same recipe as the QShell paper's d=9 corpus: Stim's rotated memory-Z circuit
with rounds = distance (or --rounds), noise from qLDPC's SI1000NoiseModel, detector samples
with separated logical observables. Inputs and truth are stored separately so
a decoder run never sees the observables.
"""

import argparse
import hashlib
import importlib.metadata
import json
from pathlib import Path

import numpy as np
import stim
from qldpc.circuits.noise_model import SI1000NoiseModel


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path: Path, value) -> None:
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def generate(distance: int, rounds: int, p: float, shots: int, seed: int, out: Path) -> dict:
    inputs = out / "inputs"
    truth = out / "truth"
    inputs.mkdir(parents=True)
    truth.mkdir()

    noiseless = stim.Circuit.generated(
        "surface_code:rotated_memory_z", distance=distance, rounds=rounds
    )
    noisy = SI1000NoiseModel(p=p).noisy_circuit(noiseless)
    detectors, observables = noisy.compile_detector_sampler(seed=seed).sample(
        shots, separate_observables=True
    )

    noiseless.to_file(inputs / "noiseless.stim")
    noisy.to_file(inputs / "noisy.stim")
    noisy.detector_error_model(decompose_errors=True).to_file(inputs / "decoder.dem")
    np.save(inputs / "detectors.npy", detectors.astype(np.uint8))
    np.save(truth / "observables.npy", observables.astype(np.uint8))

    input_manifest = {
        "schema": "qshell.si1000.inputs/1",
        "circuit": "surface_code:rotated_memory_z",
        "distance": distance,
        "rounds": rounds,
        "p": p,
        "shots": shots,
        "seed": seed,
        "noise_model": "qldpc.circuits.noise_model.SI1000NoiseModel",
        "num_detectors": noisy.num_detectors,
        "num_observables": noisy.num_observables,
        "versions": {
            name: importlib.metadata.version(name) for name in ("stim", "qldpc", "numpy")
        },
        "files": {
            name: sha256(inputs / name)
            for name in ("noiseless.stim", "noisy.stim", "decoder.dem", "detectors.npy")
        },
    }
    write_json(inputs / "manifest.json", input_manifest)
    write_json(
        truth / "manifest.json",
        {
            "input_manifest_sha256": sha256(inputs / "manifest.json"),
            "observables_sha256": sha256(truth / "observables.npy"),
        },
    )
    return {
        "p": p,
        "seed": seed,
        "shots": shots,
        "detection_event_rate": float(detectors.mean()),
        "nonzero_shots": int(detectors.any(axis=1).sum()),
        "observable_flip_rate": float(observables.mean()),
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--distance", type=int, required=True)
    parser.add_argument("--rounds", type=int, help="syndrome rounds (default: distance)")
    parser.add_argument("--p", type=float, nargs="+", required=True)
    parser.add_argument("--shots", type=int, required=True)
    parser.add_argument("--seed-base", type=int, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    rounds = args.rounds or args.distance

    args.out.mkdir(parents=True)
    summary = []
    for index, p in enumerate(args.p):
        point = args.out / f"d{args.distance}-r{rounds}-p{p:g}"
        summary.append(generate(args.distance, rounds, p, args.shots, args.seed_base + index, point))
        print(json.dumps(summary[-1]), flush=True)
    write_json(args.out / "summary.json", {"distance": args.distance, "rounds": rounds, "points": summary})


if __name__ == "__main__":
    main()
