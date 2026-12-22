"""SI1000 shot generation and observable scoring, with truth kept off decoder inputs."""

from __future__ import annotations

import argparse
import hashlib
import importlib.metadata
import json
from pathlib import Path

import numpy as np
import pymatching
import stim
from qldpc.circuits.noise_model import SI1000NoiseModel

from publication_statistics import wilson_score_interval


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def generate(
    out: Path, distance: int, probability: float, shots: int, seed: int
) -> None:
    if distance < 3 or distance % 2 == 0 or shots < 1:
        raise ValueError("require odd distance >= 3 and positive shots")
    if not np.isfinite(probability) or not 0 <= probability <= 0.2:
        raise ValueError("SI1000 p must be finite and in [0, 0.2]")
    if not 0 <= seed < 2**64:
        raise ValueError("seed must be an unsigned 64-bit integer")
    circuit = stim.Circuit.generated(
        "surface_code:rotated_memory_z", distance=distance, rounds=distance
    )
    noisy = SI1000NoiseModel(p=probability).noisy_circuit(circuit)
    dem = noisy.detector_error_model(decompose_errors=True)
    detectors, observables = noisy.compile_detector_sampler(seed=seed).sample(
        shots=shots, separate_observables=True
    )
    out.mkdir(parents=True, exist_ok=False)
    inputs = out / "inputs"
    truth = out / "truth"
    inputs.mkdir()
    truth.mkdir()
    (inputs / "noiseless.stim").write_text(str(circuit) + "\n")
    (inputs / "noisy.stim").write_text(str(noisy) + "\n")
    (inputs / "decoder.dem").write_text(str(dem) + "\n")
    np.save(inputs / "detectors.npy", detectors, allow_pickle=False)
    np.save(truth / "observables.npy", observables, allow_pickle=False)
    matching = pymatching.Matching.from_detector_error_model(dem)
    edges = []
    for edge_id, (u, v, attrs) in enumerate(matching.edges()):
        edges.append(
            {
                "id": edge_id,
                "endpoints": [int(u), int(v) if v is not None else noisy.num_detectors],
                "observable_ids": sorted(int(x) for x in attrs["fault_ids"]),
                "weight": float(attrs["weight"]),
                "error_probability": float(attrs["error_probability"]),
            }
        )
    write_json(
        inputs / "graph.json",
        {
            "vertex_num": noisy.num_detectors + 1,
            "virtual_vertices": [noisy.num_detectors],
            "edges": edges,
            "weight_policy": "unquantized log-likelihood weights from PyMatching DEM import",
            "correlation_policy": "independent graphlike components; original decomposed DEM retained",
        },
    )
    files = sorted(p.name for p in inputs.iterdir())
    write_json(
        inputs / "manifest.json",
        {
            "schema": "qshell.si1000.inputs/1",
            "circuit": "surface_code:rotated_memory_z",
            "distance": distance,
            "rounds": distance,
            "p": probability,
            "shots": shots,
            "seed": seed,
            "num_detectors": noisy.num_detectors,
            "num_observables": noisy.num_observables,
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


def load_inputs(inputs: Path) -> tuple[dict, np.ndarray]:
    manifest = json.loads((inputs / "manifest.json").read_text())
    if manifest["schema"] != "qshell.si1000.inputs/1":
        raise ValueError("unsupported corpus")
    for name, sha in manifest["files"].items():
        if Path(name).name != name or digest(inputs / name) != sha:
            raise ValueError("input integrity failure")
    detectors = np.load(inputs / "detectors.npy", allow_pickle=False)
    if detectors.dtype != np.bool_ or detectors.shape != (
        manifest["shots"],
        manifest["num_detectors"],
    ):
        raise ValueError("detector matrix mismatch")
    return manifest, detectors


def export_graph_shots(inputs: Path, output: Path, weight_scale: int = 128) -> None:
    """Export all shots for an integer-weight decoder without exposing sample truth."""
    manifest, detectors = load_inputs(inputs)
    if weight_scale < 1:
        raise ValueError("weight scale must be positive")
    graph = json.loads((inputs / "graph.json").read_text())
    weighted_edges = []
    for edge in graph["edges"]:
        weight = edge["weight"]
        if not np.isfinite(weight) or weight <= 0:
            raise ValueError("integer decoder requires finite positive graph weights")
        quantized = max(2, 2 * round(weight * weight_scale / 2))
        if quantized > 2**31 - 2:
            raise ValueError("quantized weight exceeds signed 32-bit range")
        weighted_edges.append([*edge["endpoints"], quantized])
    if not weighted_edges:
        raise ValueError("no decoder graph edges; calibrate on a nonzero-noise corpus")
    coords = stim.Circuit.from_file(inputs / "noisy.stim").get_detector_coordinates()
    positions = []
    for detector in range(manifest["num_detectors"]):
        point = coords[detector]
        if len(point) != 3:
            raise ValueError("expected spatial/temporal detector coordinates")
        positions.append(point)
    positions.append([0, 0, manifest["rounds"] + 1])
    write_json(output, {
        "schema": "qshell.decoder-graph-shots/1",
        "input_manifest_sha256": digest(inputs / "manifest.json"),
        "initializer": {
            "vertex_num": graph["vertex_num"],
            "virtual_vertices": graph["virtual_vertices"],
            "weighted_edges": weighted_edges,
        },
        "positions": positions,
        "syndromes": [np.flatnonzero(row).tolist() for row in detectors],
        "weight_policy": {
            "kind": "nearest-even-positive-integer",
            "units_per_log_likelihood": weight_scale,
            "minimum_weight": 2,
            "edge_order": "unchanged from graph.json",
        },
    })


def predict_reference(inputs: Path, output: Path) -> None:
    manifest, detectors = load_inputs(inputs)
    matching = pymatching.Matching.from_detector_error_model(
        stim.DetectorErrorModel.from_file(inputs / "decoder.dem")
    )
    predictions = matching.decode_batch(detectors)
    # No truth directory/file is read by this function.
    write_json(
        output,
        {
            "schema": "qshell.si1000.predictions/1",
            "input_manifest_sha256": digest(inputs / "manifest.json"),
            "decoder": "pymatching-reference",
            "decoder_version": importlib.metadata.version("pymatching"),
            "predicted_observables": predictions.astype(int).tolist(),
        },
    )


def score(corpus: Path, predictions_path: Path, output: Path) -> dict:
    manifest, detectors = load_inputs(corpus / "inputs")
    identity = digest(corpus / "inputs/manifest.json")
    truth_manifest = json.loads((corpus / "truth/manifest.json").read_text())
    predictions = json.loads(predictions_path.read_text())
    if predictions["schema"] != "qshell.si1000.predictions/1":
        raise ValueError("unsupported predictions")
    if (
        predictions["input_manifest_sha256"] != identity
        or truth_manifest["input_manifest_sha256"] != identity
    ):
        raise ValueError("corpus identity mismatch")
    if digest(corpus / "truth/observables.npy") != truth_manifest["observables_sha256"]:
        raise ValueError("truth integrity failure")
    truth = np.load(corpus / "truth/observables.npy", allow_pickle=False)
    if truth.dtype != np.bool_ or truth.shape != (
        manifest["shots"],
        manifest["num_observables"],
    ):
        raise ValueError("truth matrix mismatch")
    if ("predicted_observables" in predictions) == (
        "correction_edge_ids" in predictions
    ):
        raise ValueError("supply observable predictions OR correction edges")
    if "correction_edge_ids" in predictions:
        graph = json.loads((corpus / "inputs/graph.json").read_text())
        corrections = predictions["correction_edge_ids"]
        if len(corrections) != manifest["shots"]:
            raise ValueError("missing/extra decoded shots")
        predicted = np.zeros_like(truth)
        for shot, ids in enumerate(corrections):
            syndrome = np.zeros(manifest["num_detectors"], dtype=bool)
            for edge_id in ids:
                if type(edge_id) is not int or not 0 <= edge_id < len(graph["edges"]):
                    raise ValueError("invalid correction edge")
                edge = graph["edges"][edge_id]
                for vertex in edge["endpoints"]:
                    if vertex < len(syndrome):
                        syndrome[vertex] ^= True
                for observable in edge["observable_ids"]:
                    predicted[shot, observable] ^= True
            if not np.array_equal(syndrome, detectors[shot]):
                raise ValueError(f"correction does not explain syndrome of shot {shot}")
    else:
        predicted = np.asarray(predictions["predicted_observables"])
        if predicted.shape != truth.shape or not np.isin(predicted, [0, 1]).all():
            raise ValueError("prediction matrix mismatch/nonbinary values")
    failures = int(np.any(predicted != truth, axis=1).sum())
    result = {
        "schema": "qshell.si1000.score/1",
        "decoder": predictions["decoder"],
        "input_manifest_sha256": identity,
        "predictions_sha256": digest(predictions_path),
        "distance": manifest["distance"],
        "rounds": manifest["rounds"],
        "p": manifest["p"],
        "shots": manifest["shots"],
        "logical_failures": failures,
        "logical_error_rate_per_shot": failures / manifest["shots"],
        "interval": wilson_score_interval(failures, manifest["shots"]),
        "scope": "memory-Z shot/window failure, not per-round LER or deadline failure",
    }
    write_json(output, result)
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    gen = commands.add_parser("generate")
    gen.add_argument("--out", type=Path, required=True)
    gen.add_argument("--distance", type=int, required=True)
    gen.add_argument("--p", type=float, required=True)
    gen.add_argument("--shots", type=int, required=True)
    gen.add_argument("--seed", type=int, required=True)
    ref = commands.add_parser("reference")
    ref.add_argument("--inputs", type=Path, required=True)
    ref.add_argument("--out", type=Path, required=True)
    export = commands.add_parser("export-graph")
    export.add_argument("--inputs", type=Path, required=True)
    export.add_argument("--out", type=Path, required=True)
    export.add_argument("--weight-scale", type=int, default=128)
    scoring = commands.add_parser("score")
    scoring.add_argument("--corpus", type=Path, required=True)
    scoring.add_argument("--predictions", type=Path, required=True)
    scoring.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "generate":
        generate(args.out, args.distance, args.p, args.shots, args.seed)
    elif args.command == "reference":
        predict_reference(args.inputs, args.out)
    elif args.command == "export-graph":
        export_graph_shots(args.inputs, args.out, args.weight_scale)
    else:
        score(args.corpus, args.predictions, args.out)


if __name__ == "__main__":
    main()
