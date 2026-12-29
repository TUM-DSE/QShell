"""Corpus generation, decoder graph export and scoring for the lattice-surgery experiment.

    generate   sample one SI1000 corpus; write decoder inputs and, separately, the truth
    reference  PyMatching predictions on the same detector error model
    score      logical error rates of decoded corrections, with Wilson intervals

Decoder inputs never contain the sampled observables. The decoding graph is PyMatching's
graphlike reduction of the decomposed detector error model, with one virtual vertex per
boundary edge and edge weights scaled to even integers no larger than 2 * MAX_HALF_WEIGHT.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.metadata
import json
import math
from pathlib import Path

import numpy as np
import pymatching
import stim
from qldpc.circuits.noise_model import SI1000NoiseModel

from lattice_surgery import Program, build

MAX_HALF_WEIGHT = 7
OBSERVABLES = ("ZZ", "Z_A", "Z_B")


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=1, sort_keys=True) + "\n")


def wilson(
    failures: int, shots: int, z: float = 1.959963984540054
) -> tuple[float, float]:
    if shots == 0:
        return (0.0, 1.0)
    phat = failures / shots
    denom = 1 + z * z / shots
    centre = (phat + z * z / (2 * shots)) / denom
    half = (
        z * math.sqrt(phat * (1 - phat) / shots + z * z / (4 * shots * shots)) / denom
    )
    return (max(0.0, centre - half), min(1.0, centre + half))


def decoder_graph(noisy: stim.Circuit, dem: stim.DetectorErrorModel) -> dict:
    """MicroBlossom solver initializer for the graphlike part of ``dem``."""
    matching = pymatching.Matching.from_detector_error_model(dem)
    detectors = noisy.num_detectors
    coords = noisy.get_detector_coordinates()
    edges = list(matching.edges())
    max_weight = max(attrs["weight"] for _, _, attrs in edges)
    if not all(attrs["weight"] > 0 for _, _, attrs in edges):
        raise ValueError("decoder graph needs positive weights")
    positions = [[coords[d][1], coords[d][0], coords[d][2]] for d in range(detectors)]
    weighted, records, virtual = [], [], []
    for u, v, attrs in edges:
        if v is None:
            v = detectors + len(virtual)
            virtual.append(v)
            i, j, t = positions[u]
            positions.append([i, j, t + 0.5])
        weight = 2 * max(1, round(attrs["weight"] / max_weight * MAX_HALF_WEIGHT))
        weighted.append([int(u), int(v), weight])
        records.append(
            {
                "endpoints": [int(u), int(v)],
                "observables": sorted(int(x) for x in attrs["fault_ids"]),
                "weight": weight,
                "log_likelihood_weight": float(attrs["weight"]),
                "error_probability": float(attrs["error_probability"]),
            }
        )
    return {
        "initializer": {
            "vertex_num": detectors + len(virtual),
            "weighted_edges": weighted,
            "virtual_vertices": virtual,
        },
        "positions": positions,
        "edges": records,
        "weight_policy": {
            "kind": "even integer, 2 * max(1, round(w / w_max * H))",
            "max_half_weight": MAX_HALF_WEIGHT,
            "w_max": max_weight,
        },
    }


def write_defects(path: Path, detectors: np.ndarray) -> None:
    """Embedded firmware syndrome format: u32 vertex indices, each syndrome ended by 0xffffffff."""
    words = []
    for row in detectors:
        words.extend(np.flatnonzero(row).tolist())
        words.append(0xFFFFFFFF)
    path.write_bytes(np.asarray(words, dtype="<u4").tobytes())


def generate(args: argparse.Namespace) -> None:
    program = Program(
        distance=args.distance, pre=args.pre, merge=args.merge, post=args.post
    )
    circuit, layout = build(program)
    noisy = SI1000NoiseModel(p=args.p).noisy_circuit(circuit)
    dem = noisy.detector_error_model(decompose_errors=True)
    detectors, observables = noisy.compile_detector_sampler(seed=args.seed).sample(
        shots=args.shots, separate_observables=True
    )
    out = args.out
    inputs, truth = out / "inputs", out / "truth"
    inputs.mkdir(parents=True)
    truth.mkdir()
    (inputs / "noiseless.stim").write_text(str(circuit) + "\n")
    (inputs / "noisy.stim").write_text(str(noisy) + "\n")
    (inputs / "decoder.dem").write_text(str(dem) + "\n")
    write_json(inputs / "layout.json", layout)
    np.save(inputs / "detectors.npy", detectors, allow_pickle=False)
    write_defects(inputs / "cases.defects", detectors)
    write_json(inputs / "initializer.json", decoder_graph(noisy, dem))
    np.save(truth / "observables.npy", observables, allow_pickle=False)
    files = sorted(p.name for p in inputs.iterdir())
    write_json(
        inputs / "manifest.json",
        {
            "schema": "qshell.lattice-surgery.inputs/1",
            "program": {
                "distance": program.distance,
                "pre": program.pre,
                "merge": program.merge,
                "post": program.post,
            },
            "observables": list(OBSERVABLES),
            "p": args.p,
            "shots": args.shots,
            "seed": args.seed,
            "num_detectors": noisy.num_detectors,
            "noise_model": "qldpc.circuits.noise_model.SI1000NoiseModel",
            "versions": {
                name: importlib.metadata.version(name)
                for name in ("qldpc", "stim", "pymatching", "numpy")
            },
            "files": {name: digest(inputs / name) for name in files},
        },
    )
    write_json(
        truth / "manifest.json",
        {
            "input_manifest_sha256": digest(inputs / "manifest.json"),
            "observables_sha256": digest(truth / "observables.npy"),
        },
    )


def load_corpus(corpus: Path) -> tuple[dict, np.ndarray]:
    inputs = corpus / "inputs"
    manifest = json.loads((inputs / "manifest.json").read_text())
    if manifest["schema"] != "qshell.lattice-surgery.inputs/1":
        raise ValueError("unsupported corpus")
    for name, sha in manifest["files"].items():
        if digest(inputs / name) != sha:
            raise ValueError(f"input integrity failure: {name}")
    detectors = np.load(inputs / "detectors.npy", allow_pickle=False)
    return manifest, detectors


def load_truth(corpus: Path, manifest_sha: str) -> np.ndarray:
    truth_manifest = json.loads((corpus / "truth/manifest.json").read_text())
    if truth_manifest["input_manifest_sha256"] != manifest_sha:
        raise ValueError("truth belongs to another corpus")
    if digest(corpus / "truth/observables.npy") != truth_manifest["observables_sha256"]:
        raise ValueError("truth integrity failure")
    return np.load(corpus / "truth/observables.npy", allow_pickle=False)


def reference(args: argparse.Namespace) -> None:
    """PyMatching with the DEM's log-likelihood weights and with the decoder's integer weights."""
    manifest, detectors = load_corpus(args.corpus)
    dem = stim.DetectorErrorModel.from_file(args.corpus / "inputs/decoder.dem")
    graph = json.loads((args.corpus / "inputs/initializer.json").read_text())
    virtual = set(graph["initializer"]["virtual_vertices"])
    integer = pymatching.Matching()
    for edge in graph["edges"]:
        u, v = edge["endpoints"]
        if v in virtual:
            integer.add_boundary_edge(
                u, weight=edge["weight"], fault_ids=set(edge["observables"])
            )
        else:
            integer.add_edge(
                u, v, weight=edge["weight"], fault_ids=set(edge["observables"])
            )
    predictions = {
        "pymatching-dem": pymatching.Matching.from_detector_error_model(
            dem
        ).decode_batch(detectors),
        "pymatching-integer": integer.decode_batch(detectors),
    }
    write_json(
        args.out,
        {
            "schema": "qshell.lattice-surgery.reference/1",
            "input_manifest_sha256": digest(args.corpus / "inputs/manifest.json"),
            "pymatching": importlib.metadata.version("pymatching"),
            "predictions": {k: v.astype(int).tolist() for k, v in predictions.items()},
        },
    )


def corrections_to_observables(
    graph: dict, detectors: np.ndarray, lines: list[dict], key: str
) -> np.ndarray:
    edges = graph["edges"]
    real = detectors.shape[1]
    predicted = np.zeros((len(lines), len(OBSERVABLES)), dtype=bool)
    for shot, line in enumerate(lines):
        if line["index"] != shot:
            raise ValueError("corrections out of order")
        syndrome = np.zeros(real, dtype=bool)
        for e in line[key]:
            for vertex in edges[e]["endpoints"]:
                if vertex < real:
                    syndrome[vertex] ^= True
            for o in edges[e]["observables"]:
                predicted[shot, o] ^= True
        if not np.array_equal(syndrome, detectors[shot]):
            raise ValueError(f"{key} of shot {shot} does not reproduce its syndrome")
    return predicted


def rates(predicted: np.ndarray, truth: np.ndarray) -> dict:
    wrong = predicted != truth
    out = {}
    columns = {name: wrong[:, i] for i, name in enumerate(OBSERVABLES)}
    columns["any"] = wrong.any(axis=1)
    columns["patches"] = wrong[:, 1:].any(axis=1)
    for name, column in columns.items():
        failures, shots = int(column.sum()), len(column)
        low, high = wilson(failures, shots)
        out[name] = {
            "failures": failures,
            "shots": shots,
            "ler": failures / shots,
            "wilson95": [low, high],
        }
    return out


def paired(predicted: np.ndarray, other: np.ndarray, truth: np.ndarray) -> dict:
    """Exact McNemar test of two decoders on the same shots, per observable."""
    from scipy.stats import binomtest

    a, b = predicted != truth, other != truth
    columns = {name: (a[:, i], b[:, i]) for i, name in enumerate(OBSERVABLES)}
    columns["any"] = (a.any(axis=1), b.any(axis=1))
    out = {}
    for name, (x, y) in columns.items():
        only_this, only_other = int((x & ~y).sum()), int((~x & y).sum())
        n = only_this + only_other
        out[name] = {
            "only_microblossom_fails": only_this,
            "only_reference_fails": only_other,
            "p_value": binomtest(only_this, n, 0.5).pvalue if n else 1.0,
        }
    return out


def score(args: argparse.Namespace) -> None:
    manifest, detectors = load_corpus(args.corpus)
    identity = digest(args.corpus / "inputs/manifest.json")
    truth = load_truth(args.corpus, identity)
    graph = json.loads((args.corpus / "inputs/initializer.json").read_text())
    lines = [json.loads(line) for line in args.corrections.read_text().splitlines()]
    if len(lines) != manifest["shots"]:
        raise ValueError(f"{len(lines)} corrections for {manifest['shots']} shots")
    microblossom = corrections_to_observables(graph, detectors, lines, "correction")
    fusion = corrections_to_observables(graph, detectors, lines, "reference_correction")
    result = {
        "schema": "qshell.lattice-surgery.score/1",
        "input_manifest_sha256": identity,
        "corrections_sha256": digest(args.corrections),
        "p": manifest["p"],
        "shots": manifest["shots"],
        "decoders": {
            "microblossom-rtl": rates(microblossom, truth),
            "fusion-blossom-integer": rates(fusion, truth),
        },
        "paired_vs_microblossom": {
            "fusion-blossom-integer": paired(microblossom, fusion, truth)
        },
    }
    if args.reference:
        ref = json.loads(args.reference.read_text())
        if ref["input_manifest_sha256"] != identity:
            raise ValueError("reference belongs to another corpus")
        for name, values in ref["predictions"].items():
            values = np.asarray(values, dtype=bool)
            result["decoders"][name] = rates(values, truth)
            result["paired_vs_microblossom"][name] = paired(microblossom, values, truth)
    write_json(args.out, result)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    gen = commands.add_parser("generate")
    gen.add_argument("--out", type=Path, required=True)
    gen.add_argument("--p", type=float, required=True)
    gen.add_argument("--shots", type=int, required=True)
    gen.add_argument("--seed", type=int, required=True)
    gen.add_argument("--distance", type=int, default=3)
    gen.add_argument("--pre", type=int, default=3)
    gen.add_argument("--merge", type=int, default=3)
    gen.add_argument("--post", type=int, default=3)
    ref = commands.add_parser("reference")
    ref.add_argument("--corpus", type=Path, required=True)
    ref.add_argument("--out", type=Path, required=True)
    sc = commands.add_parser("score")
    sc.add_argument("--corpus", type=Path, required=True)
    sc.add_argument("--corrections", type=Path, required=True)
    sc.add_argument("--reference", type=Path)
    sc.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    {"generate": generate, "reference": reference, "score": score}[args.command](args)


if __name__ == "__main__":
    main()
