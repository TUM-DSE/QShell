#!/usr/bin/env python3
"""Generate and validate deterministic Stim-backed QShell evaluation traces."""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import re
import struct
import sys
from collections.abc import Iterable, Iterator
from typing import Any

import jsonschema
import stim

import artifact_stream

GENERATOR_NAME = "qshell-stim-trace-generator"
GENERATOR_FORMAT = 1
MANIFEST_SCHEMA = "qshell-stim-trace-manifest"
MANIFEST_FORMAT = 1
MANIFEST_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-trace-manifest-1.json"
)
STREAM_MANIFEST_FORMAT = 2
STREAM_MANIFEST_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-trace-manifest-2.json"
)
STREAM_GENERATOR_FORMAT = 2
STREAM_BATCH_SHOTS = artifact_stream.STREAM_BATCH_ROWS
EVENT_RECORD = struct.Struct("<IQ")
EVENT_RECORD_ENCODING = "little-endian-u32-round-id-u64-arrival-ns"
EVENT_IDENTITY = {
    "scheme": "shard-shot-v1",
    "sample_id": "{shard_id}/shot-{shot_index:012d}",
    "event_id": "{patch_id}/{shard_id}/shot-{shot_index:012d}",
    "stream_order": "manifest-shard-order-then-shot-index",
    "offset_rule": (
        "row_offset=shard.event_row_offset+shot_index;"
        "byte_offset=row_offset*event_stream.row_bytes"
    ),
}
SAMPLE_OFFSETS = {
    "detectors": "byte_offset=shot_index*dimensions.detector_bytes_per_shot",
    "observables": "byte_offset=shot_index*dimensions.observable_bytes_per_shot",
}
SUPPORTED_DISTANCES = {3, 9}
PHYSICAL_ERROR_RATE = 0.001
DEADLINE_NS = 1000
WORKLOAD_CONTRACT = {
    "work_unit": "one-stim-shot",
    "stim_rounds_per_work_unit": None,
    "deadline_ns": DEADLINE_NS,
    "deadline_boundary": "completion-at-or-after-deadline-is-late",
    "patch_context_mapping": "one-memory-patch-per-context-and-logical-qubit",
}
IDENTIFIER_PATTERN = re.compile(r"^[a-z0-9][a-z0-9._-]*$")
EVENT_IDENTIFIER_PATTERN = re.compile(r"^[a-z0-9][a-z0-9._/-]*$")
BIT_ORDERING = {
    "encoding": "packed-little-endian-bits",
    "sample_layout": "shot-major-contiguous",
    "detector_bits": (
        "Detector index i is bit (i mod 8) of byte floor(i / 8), "
        "least-significant bit first, within one shot."
    ),
    "observable_bits": (
        "Observable index i is bit (i mod 8) of byte floor(i / 8), "
        "least-significant bit first, within one shot."
    ),
    "padding_bits": "Unused high bits in each shot's final byte are zero.",
}
NOISE_KEYS = {
    "after_clifford_depolarization",
    "before_round_data_depolarization",
    "before_measure_flip_probability",
    "after_reset_flip_probability",
}
DEM_KEYS = {
    "decompose_errors",
    "flatten_loops",
    "allow_gauge_detectors",
    "approximate_disjoint_errors",
    "ignore_decomposition_failures",
    "block_decomposition_from_introducing_remnant_edges",
}


def canonical_bytes(value: Any) -> bytes:
    return json.dumps(
        value, sort_keys=True, separators=(",", ":"), ensure_ascii=True
    ).encode("utf-8")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_json(path: pathlib.Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError(f"failed to read JSON {path}: {error}") from error


def write_json(path: pathlib.Path, value: Any) -> None:
    path.write_text(
        json.dumps(value, sort_keys=True, indent=2, ensure_ascii=True) + "\n",
        encoding="utf-8",
    )


def require_object(value: Any, keys: set[str], path: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise ValueError(f"{path} must be an object")
    if set(value) != keys:
        missing = sorted(keys - set(value))
        unknown = sorted(set(value) - keys)
        raise ValueError(f"{path} fields differ (missing={missing}, unknown={unknown})")
    return value


def require_string(value: Any, path: str) -> str:
    if not isinstance(value, str) or not value:
        raise ValueError(f"{path} must be a nonempty string")
    return value


def require_identifier(value: Any, path: str) -> str:
    result = require_string(value, path)
    if IDENTIFIER_PATTERN.fullmatch(result) is None:
        raise ValueError(
            f"{path} must contain only lowercase letters, digits, '.', '_', or '-'"
        )
    return result


def require_event_identifier(value: Any, path: str) -> str:
    result = require_string(value, path)
    if EVENT_IDENTIFIER_PATTERN.fullmatch(result) is None:
        raise ValueError(f"{path} is not a valid event identifier")
    return result


def require_uint(value: Any, path: str, minimum: int = 0) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < minimum:
        raise ValueError(f"{path} must be an integer >= {minimum}")
    if value >= 1 << 64:
        raise ValueError(f"{path} must fit in an unsigned 64-bit integer")
    return value


def require_probability(value: Any, path: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f"{path} must be a number")
    result = float(value)
    if not 0 <= result <= 1:
        raise ValueError(f"{path} must be between zero and one")
    return result


def require_bool(value: Any, path: str) -> bool:
    if not isinstance(value, bool):
        raise ValueError(f"{path} must be a boolean")
    return value


def require_relative_path(value: Any, path: str) -> pathlib.PurePosixPath:
    text = require_string(value, path)
    result = pathlib.PurePosixPath(text)
    if (
        result.is_absolute()
        or ".." in result.parts
        or "." in result.parts
        or result.as_posix() != text
    ):
        raise ValueError(f"{path} must be a normalized relative path")
    return result


def stim_text(value: Any) -> bytes:
    text = str(value)
    if not text.endswith("\n"):
        text += "\n"
    return text.encode("utf-8")


def generated_circuit(experiment: dict[str, Any]) -> stim.Circuit:
    noise = experiment["noise"]
    return stim.Circuit.generated(
        experiment["circuit_family"],
        distance=experiment["distance"],
        rounds=experiment["rounds"],
        after_clifford_depolarization=noise["after_clifford_depolarization"],
        before_round_data_depolarization=noise["before_round_data_depolarization"],
        before_measure_flip_probability=noise["before_measure_flip_probability"],
        after_reset_flip_probability=noise["after_reset_flip_probability"],
    )


def generated_dem(
    circuit: stim.Circuit, options: dict[str, Any]
) -> stim.DetectorErrorModel:
    return circuit.detector_error_model(
        decompose_errors=options["decompose_errors"],
        flatten_loops=options["flatten_loops"],
        allow_gauge_detectors=options["allow_gauge_detectors"],
        approximate_disjoint_errors=options["approximate_disjoint_errors"],
        ignore_decomposition_failures=options["ignore_decomposition_failures"],
        block_decomposition_from_introducing_remnant_edges=options[
            "block_decomposition_from_introducing_remnant_edges"
        ],
    )


def validate_config(value: Any) -> dict[str, Any]:
    root = require_object(
        value,
        {"format", "experiment", "sampling", "trace", "evaluation"},
        "config",
    )
    if require_uint(root["format"], "config.format", 1) != 1:
        raise ValueError("unsupported config format")

    experiment = require_object(
        root["experiment"],
        {
            "circuit_family",
            "code_family",
            "basis",
            "distance",
            "rounds",
            "noise",
            "detector_error_model",
        },
        "config.experiment",
    )
    circuit_family = require_string(
        experiment["circuit_family"], "config.experiment.circuit_family"
    )
    if circuit_family != "surface_code:rotated_memory_z":
        raise ValueError("circuit_family must be surface_code:rotated_memory_z")
    if (
        require_string(experiment["code_family"], "config.experiment.code_family")
        != "surface"
    ):
        raise ValueError("the evaluator code_family must be 'surface'")
    if require_string(experiment["basis"], "config.experiment.basis") != "z":
        raise ValueError("basis must be 'z'")
    experiment["distance"] = require_uint(
        experiment["distance"], "config.experiment.distance", 3
    )
    if experiment["distance"] not in SUPPORTED_DISTANCES:
        raise ValueError("distance must be 3 or 9")
    experiment["rounds"] = require_uint(
        experiment["rounds"], "config.experiment.rounds", 1
    )
    if experiment["rounds"] != experiment["distance"]:
        raise ValueError("rounds must equal distance")
    noise = require_object(experiment["noise"], NOISE_KEYS, "config.experiment.noise")
    for key in sorted(NOISE_KEYS):
        noise[key] = require_probability(noise[key], f"config.experiment.noise.{key}")
        if noise[key] != PHYSICAL_ERROR_RATE:
            raise ValueError(f"config.experiment.noise.{key} must equal 0.001")
    dem = require_object(
        experiment["detector_error_model"],
        DEM_KEYS,
        "config.experiment.detector_error_model",
    )
    for key in sorted(DEM_KEYS):
        dem[key] = require_bool(
            dem[key], f"config.experiment.detector_error_model.{key}"
        )

    sampling = require_object(root["sampling"], {"shards"}, "config.sampling")
    if not isinstance(sampling["shards"], list) or not sampling["shards"]:
        raise ValueError("config.sampling.shards must be a nonempty array")
    shard_ids: set[str] = set()
    shard_seeds: set[int] = set()
    shard_shots: dict[str, int] = {}
    for index, raw_shard in enumerate(sampling["shards"]):
        shard = require_object(
            raw_shard,
            {"shard_id", "seed", "shots"},
            f"config.sampling.shards[{index}]",
        )
        shard_id = require_identifier(
            shard["shard_id"], f"config.sampling.shards[{index}].shard_id"
        )
        if shard_id in shard_ids:
            raise ValueError(f"duplicate shard_id: {shard_id}")
        shard_ids.add(shard_id)
        shard["seed"] = require_uint(
            shard["seed"], f"config.sampling.shards[{index}].seed"
        )
        if shard["seed"] in shard_seeds:
            raise ValueError(f"duplicate shard seed: {shard['seed']}")
        shard_seeds.add(shard["seed"])
        shard["shots"] = require_uint(
            shard["shots"], f"config.sampling.shards[{index}].shots", 1
        )
        shard_shots[shard_id] = shard["shots"]

    trace = require_object(root["trace"], {"patches"}, "config.trace")
    if not isinstance(trace["patches"], list) or not trace["patches"]:
        raise ValueError("config.trace.patches must be a nonempty array")
    patch_ids: set[str] = set()
    context_ids: set[int] = set()
    event_ids: set[str] = set()
    sample_uses: set[tuple[str, int]] = set()
    for patch_index, raw_patch in enumerate(trace["patches"]):
        patch_path = f"config.trace.patches[{patch_index}]"
        patch = require_object(
            raw_patch,
            {"patch_id", "context_id", "request_time_ns", "events"},
            patch_path,
        )
        patch_id = require_identifier(patch["patch_id"], f"{patch_path}.patch_id")
        context_id = require_uint(patch["context_id"], f"{patch_path}.context_id", 1)
        if context_id >= 1 << 32:
            raise ValueError(f"{patch_path}.context_id must fit in uint32")
        if patch_id in patch_ids or context_id in context_ids:
            raise ValueError("patch_id and context_id must each be unique")
        patch_ids.add(patch_id)
        context_ids.add(context_id)
        request_time = require_uint(
            patch["request_time_ns"], f"{patch_path}.request_time_ns"
        )
        if not isinstance(patch["events"], list) or not patch["events"]:
            raise ValueError(f"{patch_path}.events must be a nonempty array")
        previous_arrival: int | None = None
        previous_round: int | None = None
        for event_index, raw_event in enumerate(patch["events"]):
            event_path = f"{patch_path}.events[{event_index}]"
            event = require_object(
                raw_event,
                {
                    "event_id",
                    "round_id",
                    "arrival_ns",
                    "deadline_ns",
                    "shard_id",
                    "shot_index",
                },
                event_path,
            )
            event_id = require_event_identifier(
                event["event_id"], f"{event_path}.event_id"
            )
            if event_id in event_ids:
                raise ValueError(f"duplicate event_id: {event_id}")
            event_ids.add(event_id)
            round_id = require_uint(event["round_id"], f"{event_path}.round_id")
            if round_id >= 1 << 32:
                raise ValueError(f"{event_path}.round_id must fit in uint32")
            arrival = require_uint(event["arrival_ns"], f"{event_path}.arrival_ns")
            deadline = require_uint(event["deadline_ns"], f"{event_path}.deadline_ns")
            if arrival < request_time or deadline <= arrival:
                raise ValueError(
                    f"{event_path} must arrive after the request and have a later deadline"
                )
            if deadline - arrival != DEADLINE_NS:
                raise ValueError(
                    f"{event_path} deadline must be exactly {DEADLINE_NS} ns after arrival"
                )
            if previous_arrival is not None and arrival < previous_arrival:
                raise ValueError(f"{patch_path}.events must be ordered by arrival")
            if previous_round is not None and round_id != previous_round + 1:
                raise ValueError(f"{patch_path}.round_id values must be contiguous")
            previous_arrival = arrival
            previous_round = round_id
            shard_id = require_string(event["shard_id"], f"{event_path}.shard_id")
            shot_index = require_uint(event["shot_index"], f"{event_path}.shot_index")
            if shard_id not in shard_shots or shot_index >= shard_shots[shard_id]:
                raise ValueError(f"{event_path} references an unknown sample")
            sample = (shard_id, shot_index)
            if sample in sample_uses:
                raise ValueError(f"sample is assigned to multiple events: {sample}")
            sample_uses.add(sample)
    expected_samples = {
        (shard_id, shot_index)
        for shard_id, shots in shard_shots.items()
        for shot_index in range(shots)
    }
    if sample_uses != expected_samples:
        raise ValueError("every configured shot must be assigned to exactly one event")

    evaluation = require_object(
        root["evaluation"],
        {"name", "policy", "platform", "service"},
        "config.evaluation",
    )
    require_string(evaluation["name"], "config.evaluation.name")
    policy = require_string(evaluation["policy"], "config.evaluation.policy")
    if policy not in {"static", "generic", "qshell", "qshell-timeshare"}:
        raise ValueError("config.evaluation.policy is unsupported for explicit traces")
    platform = require_object(
        evaluation["platform"],
        {"target", "slots", "clock_hz", "dispatch_cycles", "return_cycles", "peer_ns"},
        "config.evaluation.platform",
    )
    require_string(platform["target"], "config.evaluation.platform.target")
    for key, minimum in {
        "slots": 1,
        "clock_hz": 1,
        "dispatch_cycles": 0,
        "return_cycles": 0,
        "peer_ns": 0,
    }.items():
        platform[key] = require_uint(
            platform[key], f"config.evaluation.platform.{key}", minimum
        )
    service = require_object(
        evaluation["service"],
        {
            "service_name",
            "code_family",
            "problem_size",
            "decoder_class",
            "quality_class",
            "decoder_latency_ns",
            "service_rate_records_per_second",
            "max_streams",
            "queue_records",
            "output_window_rounds",
        },
        "config.evaluation.service",
    )
    for key in {
        "service_name",
        "code_family",
        "decoder_class",
        "quality_class",
    }:
        require_string(service[key], f"config.evaluation.service.{key}")
    for key, minimum in {
        "problem_size": 1,
        "decoder_latency_ns": 1,
        "service_rate_records_per_second": 1,
        "max_streams": 1,
        "queue_records": 1,
        "output_window_rounds": 0,
    }.items():
        service[key] = require_uint(
            service[key], f"config.evaluation.service.{key}", minimum
        )
    if service["code_family"] != experiment["code_family"]:
        raise ValueError("evaluation service code_family differs from the experiment")
    if service["problem_size"] != experiment["distance"]:
        raise ValueError("evaluation service problem_size differs from the distance")
    return root


def add_artifact(
    artifacts: list[dict[str, Any]],
    output: pathlib.Path,
    artifact_id: str,
    kind: str,
    relative_path: pathlib.PurePosixPath,
    data: bytes,
) -> None:
    destination = output.joinpath(*relative_path.parts)
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(data)
    artifacts.append(
        {
            "artifact_id": artifact_id,
            "kind": kind,
            "path": relative_path.as_posix(),
            "bytes": len(data),
            "sha256": sha256_bytes(data),
        }
    )


def trace_identity(manifest: dict[str, Any]) -> dict[str, Any]:
    return {
        "$schema": manifest["$schema"],
        "schema": manifest["schema"],
        "format": manifest["format"],
        "generator": manifest["generator"],
        "experiment": manifest["experiment"],
        "workload_contract": manifest["workload_contract"],
        "dimensions": manifest["dimensions"],
        "bit_ordering": manifest["bit_ordering"],
        "sampling": manifest["sampling"],
        "artifacts": manifest["artifacts"],
        "patches": manifest["patches"],
        "events": manifest["events"],
    }


def generate_format1(config_path: pathlib.Path, output: pathlib.Path) -> None:
    config = validate_config(read_json(config_path))
    if output.exists():
        if not output.is_dir() or any(output.iterdir()):
            raise ValueError(
                f"output directory must not exist or must be empty: {output}"
            )
    else:
        output.mkdir(parents=True)

    experiment = config["experiment"]
    circuit = generated_circuit(experiment)
    dem = generated_dem(circuit, experiment["detector_error_model"])
    detector_bytes = (circuit.num_detectors + 7) // 8
    observable_bytes = (circuit.num_observables + 7) // 8
    if circuit.num_detectors <= 0 or circuit.num_observables <= 0:
        raise ValueError(
            "the generated memory circuit must have detectors and observables"
        )
    if (
        dem.num_detectors != circuit.num_detectors
        or dem.num_observables != circuit.num_observables
    ):
        raise ValueError("circuit and detector error model dimensions differ")

    artifacts: list[dict[str, Any]] = []
    configuration_data = (
        json.dumps(config, sort_keys=True, indent=2, ensure_ascii=True) + "\n"
    ).encode("utf-8")
    add_artifact(
        artifacts,
        output,
        "generation-config",
        "generation-config",
        pathlib.PurePosixPath("artifacts/generation-config.json"),
        configuration_data,
    )
    add_artifact(
        artifacts,
        output,
        "stim-circuit",
        "stim-circuit",
        pathlib.PurePosixPath("artifacts/circuit.stim"),
        stim_text(circuit),
    )
    add_artifact(
        artifacts,
        output,
        "detector-error-model",
        "stim-detector-error-model",
        pathlib.PurePosixPath("artifacts/detector-error-model.dem"),
        stim_text(dem),
    )
    coordinates = [
        {
            "detector": detector,
            "coordinates": [float(value) for value in coordinates],
        }
        for detector, coordinates in sorted(circuit.get_detector_coordinates().items())
    ]
    coordinates_data = (
        json.dumps(coordinates, sort_keys=True, indent=2, ensure_ascii=True) + "\n"
    ).encode("utf-8")
    add_artifact(
        artifacts,
        output,
        "detector-coordinates",
        "stim-detector-coordinates",
        pathlib.PurePosixPath("artifacts/detector-coordinates.json"),
        coordinates_data,
    )

    shard_samples: dict[tuple[str, int], tuple[bytes, bytes]] = {}
    manifest_shards: list[dict[str, Any]] = []
    for raw_shard in config["sampling"]["shards"]:
        shard_id = raw_shard["shard_id"]
        seed = raw_shard["seed"]
        shots = raw_shard["shots"]
        detector_artifact_id = f"detectors-{shard_id}"
        observable_artifact_id = f"observables-{shard_id}"
        detector_path = pathlib.PurePosixPath(f"artifacts/{shard_id}.detectors.b8")
        observable_path = pathlib.PurePosixPath(f"artifacts/{shard_id}.observables.b8")
        sampler = circuit.compile_detector_sampler(seed=seed)
        detector_samples, observable_samples = sampler.sample(
            shots=shots, separate_observables=True, bit_packed=True
        )
        if tuple(detector_samples.shape) != (shots, detector_bytes):
            raise ValueError("Stim returned unexpected detector sample dimensions")
        if tuple(observable_samples.shape) != (shots, observable_bytes):
            raise ValueError("Stim returned unexpected observable sample dimensions")
        detector_data = detector_samples.tobytes(order="C")
        observable_data = observable_samples.tobytes(order="C")
        add_artifact(
            artifacts,
            output,
            detector_artifact_id,
            "packed-detector-samples",
            detector_path,
            detector_data,
        )
        add_artifact(
            artifacts,
            output,
            observable_artifact_id,
            "packed-observable-samples",
            observable_path,
            observable_data,
        )
        for shot_index in range(shots):
            detector_offset = shot_index * detector_bytes
            observable_offset = shot_index * observable_bytes
            shard_samples[(shard_id, shot_index)] = (
                detector_data[detector_offset : detector_offset + detector_bytes],
                observable_data[
                    observable_offset : observable_offset + observable_bytes
                ],
            )
        manifest_shards.append(
            {
                "shard_id": shard_id,
                "seed": seed,
                "shots": shots,
                "detector_artifact_id": detector_artifact_id,
                "observable_artifact_id": observable_artifact_id,
            }
        )

    patches: list[dict[str, Any]] = []
    events: list[dict[str, Any]] = []
    for raw_patch in config["trace"]["patches"]:
        patch_id = raw_patch["patch_id"]
        context_id = raw_patch["context_id"]
        patches.append(
            {
                "patch_id": patch_id,
                "context_id": context_id,
                "request_time_ns": raw_patch["request_time_ns"],
            }
        )
        for raw_event in raw_patch["events"]:
            shard_id = raw_event["shard_id"]
            shot_index = raw_event["shot_index"]
            detector_data, observable_data = shard_samples[(shard_id, shot_index)]
            shard = next(
                candidate
                for candidate in manifest_shards
                if candidate["shard_id"] == shard_id
            )
            sample_id = f"{shard_id}/shot-{shot_index:06d}"
            events.append(
                {
                    "event_id": raw_event["event_id"],
                    "sample_id": sample_id,
                    "patch_id": patch_id,
                    "context_id": context_id,
                    "round_id": raw_event["round_id"],
                    "arrival_ns": raw_event["arrival_ns"],
                    "deadline_ns": raw_event["deadline_ns"],
                    "detectors": {
                        "artifact_id": shard["detector_artifact_id"],
                        "shot_index": shot_index,
                        "byte_offset": shot_index * detector_bytes,
                        "byte_count": detector_bytes,
                        "bit_count": circuit.num_detectors,
                        "sha256": sha256_bytes(detector_data),
                    },
                    "observables": {
                        "artifact_id": shard["observable_artifact_id"],
                        "shot_index": shot_index,
                        "byte_offset": shot_index * observable_bytes,
                        "byte_count": observable_bytes,
                        "bit_count": circuit.num_observables,
                        "sha256": sha256_bytes(observable_data),
                    },
                }
            )

    workload_contract = dict(WORKLOAD_CONTRACT)
    workload_contract["stim_rounds_per_work_unit"] = experiment["rounds"]
    manifest: dict[str, Any] = {
        "$schema": MANIFEST_SCHEMA_ID,
        "schema": MANIFEST_SCHEMA,
        "format": MANIFEST_FORMAT,
        "trace_id": "pending",
        "generator": {
            "name": GENERATOR_NAME,
            "format": GENERATOR_FORMAT,
            "stim_version": stim.__version__,
            "configuration_sha256": sha256_bytes(canonical_bytes(config)),
        },
        "experiment": experiment,
        "workload_contract": workload_contract,
        "dimensions": {
            "qubits": circuit.num_qubits,
            "measurements": circuit.num_measurements,
            "detectors": circuit.num_detectors,
            "observables": circuit.num_observables,
            "detector_bytes_per_shot": detector_bytes,
            "observable_bytes_per_shot": observable_bytes,
        },
        "bit_ordering": BIT_ORDERING,
        "sampling": {
            "total_shots": sum(shard["shots"] for shard in manifest_shards),
            "shards": manifest_shards,
        },
        "artifacts": artifacts,
        "patches": patches,
        "events": events,
    }
    manifest["trace_id"] = "sha256:" + sha256_bytes(
        canonical_bytes(trace_identity(manifest))
    )
    write_json(output / "manifest.json", manifest)

    evaluation = config["evaluation"]
    scenario = {
        "format": 1,
        "name": evaluation["name"],
        "policy": evaluation["policy"],
        "platform": evaluation["platform"],
        "service": evaluation["service"],
        "workload": {"trace_manifest": "manifest.json"},
    }
    write_json(output / "scenario.json", scenario)


def artifact_map(manifest: dict[str, Any]) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    for artifact in manifest["artifacts"]:
        artifact_id = artifact["artifact_id"]
        if artifact_id in result:
            raise ValueError(f"duplicate artifact_id: {artifact_id}")
        result[artifact_id] = artifact
    return result


def check_padding(data: bytes, bit_count: int, path: str) -> None:
    remainder = bit_count % 8
    if remainder == 0 or not data:
        return
    allowed = (1 << remainder) - 1
    if data[-1] & ~allowed:
        raise ValueError(f"{path} has nonzero padding bits")


def validate_manifest_format1(
    manifest_path: pathlib.Path,
    schema_path: pathlib.Path,
    expected_stim_version: str | None,
) -> None:
    manifest = read_json(manifest_path)
    schema = read_json(schema_path)
    jsonschema.Draft202012Validator.check_schema(schema)
    jsonschema.Draft202012Validator(schema).validate(manifest)
    if manifest["$schema"] != MANIFEST_SCHEMA_ID:
        raise ValueError("manifest references an unsupported schema identifier")
    if manifest["schema"] != MANIFEST_SCHEMA or manifest["format"] != MANIFEST_FORMAT:
        raise ValueError("manifest schema name or format is unsupported")
    if (
        manifest["generator"]["name"] != GENERATOR_NAME
        or manifest["generator"]["format"] != GENERATOR_FORMAT
    ):
        raise ValueError("manifest generator identity is unsupported")
    if (
        expected_stim_version is not None
        and manifest["generator"]["stim_version"] != expected_stim_version
    ):
        raise ValueError(
            "manifest Stim version differs from the expected pinned version"
        )
    if manifest["generator"]["stim_version"] != stim.__version__:
        raise ValueError("manifest Stim version differs from the validating runtime")
    if manifest["bit_ordering"] != BIT_ORDERING:
        raise ValueError("manifest bit ordering is not canonical")
    workload_contract = dict(WORKLOAD_CONTRACT)
    workload_contract["stim_rounds_per_work_unit"] = manifest["experiment"]["rounds"]
    if manifest["workload_contract"] != workload_contract:
        raise ValueError("manifest workload contract is not canonical")

    root = manifest_path.parent
    artifacts = artifact_map(manifest)
    if len({artifact["path"] for artifact in artifacts.values()}) != len(artifacts):
        raise ValueError("artifact paths must be unique")
    artifact_data: dict[str, bytes] = {}
    for artifact_id, artifact in artifacts.items():
        relative = require_relative_path(
            artifact["path"], f"artifact {artifact_id} path"
        )
        path = root.joinpath(*relative.parts)
        if path.is_symlink() or not path.is_file():
            raise ValueError(
                f"artifact is missing or not a regular file: {artifact_id}"
            )
        data = path.read_bytes()
        if len(data) != artifact["bytes"] or sha256_bytes(data) != artifact["sha256"]:
            raise ValueError(f"artifact size/checksum mismatch: {artifact_id}")
        artifact_data[artifact_id] = data

    expected_kinds = {
        "generation-config": "generation-config",
        "stim-circuit": "stim-circuit",
        "detector-error-model": "stim-detector-error-model",
        "detector-coordinates": "stim-detector-coordinates",
    }
    for artifact_id, kind in expected_kinds.items():
        if artifacts.get(artifact_id, {}).get("kind") != kind:
            raise ValueError(f"missing canonical artifact: {artifact_id}")

    configuration = validate_config(
        json.loads(artifact_data["generation-config"].decode("utf-8"))
    )
    if (
        sha256_bytes(canonical_bytes(configuration))
        != manifest["generator"]["configuration_sha256"]
    ):
        raise ValueError("generation configuration checksum is inconsistent")
    experiment = manifest["experiment"]
    if configuration["experiment"] != experiment:
        raise ValueError(
            "generation configuration experiment differs from the manifest"
        )
    circuit = stim.Circuit(artifact_data["stim-circuit"].decode("utf-8"))
    expected_circuit = generated_circuit(experiment)
    if stim_text(circuit) != stim_text(expected_circuit):
        raise ValueError("circuit artifact differs from the declared experiment")
    dem = stim.DetectorErrorModel(artifact_data["detector-error-model"].decode("utf-8"))
    expected_dem = generated_dem(expected_circuit, experiment["detector_error_model"])
    if stim_text(dem) != stim_text(expected_dem):
        raise ValueError("DEM artifact differs from the declared circuit/options")

    dimensions = manifest["dimensions"]
    expected_dimensions = {
        "qubits": circuit.num_qubits,
        "measurements": circuit.num_measurements,
        "detectors": circuit.num_detectors,
        "observables": circuit.num_observables,
        "detector_bytes_per_shot": (circuit.num_detectors + 7) // 8,
        "observable_bytes_per_shot": (circuit.num_observables + 7) // 8,
    }
    if dimensions != expected_dimensions:
        raise ValueError("manifest dimensions differ from the circuit")
    if (
        dem.num_detectors != dimensions["detectors"]
        or dem.num_observables != dimensions["observables"]
    ):
        raise ValueError("DEM dimensions differ from the manifest")
    expected_coordinates = [
        {
            "detector": detector,
            "coordinates": [float(value) for value in coordinates],
        }
        for detector, coordinates in sorted(circuit.get_detector_coordinates().items())
    ]
    if (
        json.loads(artifact_data["detector-coordinates"].decode("utf-8"))
        != expected_coordinates
    ):
        raise ValueError("detector-coordinate artifact differs from the circuit")

    configured_shards = {
        shard["shard_id"]: shard for shard in configuration["sampling"]["shards"]
    }
    shards: dict[str, dict[str, Any]] = {}
    expected_artifact_ids = set(expected_kinds)
    total_shots = 0
    for shard in manifest["sampling"]["shards"]:
        shard_id = shard["shard_id"]
        if shard_id in shards:
            raise ValueError(f"duplicate shard_id: {shard_id}")
        configured_shard = configured_shards.get(shard_id)
        if (
            configured_shard is None
            or {
                "shard_id": shard_id,
                "seed": shard["seed"],
                "shots": shard["shots"],
            }
            != configured_shard
        ):
            raise ValueError("manifest shard differs from the generation configuration")
        shards[shard_id] = shard
        total_shots += shard["shots"]
        expected_artifact_ids.update(
            {shard["detector_artifact_id"], shard["observable_artifact_id"]}
        )
        detector_artifact = artifacts[shard["detector_artifact_id"]]
        observable_artifact = artifacts[shard["observable_artifact_id"]]
        if detector_artifact["kind"] != "packed-detector-samples":
            raise ValueError("shard detector artifact has the wrong kind")
        if observable_artifact["kind"] != "packed-observable-samples":
            raise ValueError("shard observable artifact has the wrong kind")
        if (
            detector_artifact["bytes"]
            != shard["shots"] * dimensions["detector_bytes_per_shot"]
        ):
            raise ValueError("shard detector artifact has the wrong size")
        if (
            observable_artifact["bytes"]
            != shard["shots"] * dimensions["observable_bytes_per_shot"]
        ):
            raise ValueError("shard observable artifact has the wrong size")
        sampler = expected_circuit.compile_detector_sampler(seed=shard["seed"])
        detector_samples, observable_samples = sampler.sample(
            shots=shard["shots"], separate_observables=True, bit_packed=True
        )
        if (
            detector_samples.tobytes(order="C")
            != artifact_data[shard["detector_artifact_id"]]
            or observable_samples.tobytes(order="C")
            != artifact_data[shard["observable_artifact_id"]]
        ):
            raise ValueError("packed samples differ from deterministic Stim replay")
    if len(shards) != len(configured_shards):
        raise ValueError("manifest shards differ from the generation configuration")
    if total_shots != manifest["sampling"]["total_shots"]:
        raise ValueError("sampling total_shots is inconsistent")
    if set(artifacts) != expected_artifact_ids:
        raise ValueError("manifest contains missing or unknown artifacts")

    patches = {patch["patch_id"]: patch for patch in manifest["patches"]}
    if len(patches) != len(manifest["patches"]):
        raise ValueError("duplicate patch_id")
    if len({patch["context_id"] for patch in patches.values()}) != len(patches):
        raise ValueError("duplicate patch context_id")
    expected_patch_declarations = [
        {
            "patch_id": patch["patch_id"],
            "context_id": patch["context_id"],
            "request_time_ns": patch["request_time_ns"],
        }
        for patch in configuration["trace"]["patches"]
    ]
    if manifest["patches"] != expected_patch_declarations:
        raise ValueError("manifest patches differ from the generation configuration")
    configured_events = {
        event["event_id"]: (patch, event)
        for patch in configuration["trace"]["patches"]
        for event in patch["events"]
    }
    event_ids: set[str] = set()
    sample_ids: set[str] = set()
    used_samples: set[tuple[str, int]] = set()
    patch_events: dict[str, list[dict[str, Any]]] = {
        patch_id: [] for patch_id in patches
    }
    detector_artifact_to_shard = {
        shard["detector_artifact_id"]: shard for shard in shards.values()
    }
    observable_artifact_to_shard = {
        shard["observable_artifact_id"]: shard for shard in shards.values()
    }
    for event in manifest["events"]:
        if event["event_id"] in event_ids or event["sample_id"] in sample_ids:
            raise ValueError("event_id and sample_id must each be unique")
        event_ids.add(event["event_id"])
        sample_ids.add(event["sample_id"])
        patch = patches.get(event["patch_id"])
        if patch is None or event["context_id"] != patch["context_id"]:
            raise ValueError("event patch/context association is invalid")
        if (
            event["arrival_ns"] < patch["request_time_ns"]
            or event["deadline_ns"] <= event["arrival_ns"]
            or event["deadline_ns"] - event["arrival_ns"] != DEADLINE_NS
        ):
            raise ValueError("event arrival/deadline association is invalid")
        configured = configured_events.get(event["event_id"])
        if configured is None:
            raise ValueError(
                "manifest event is absent from the generation configuration"
            )
        configured_patch, configured_event = configured
        if (
            event["patch_id"] != configured_patch["patch_id"]
            or event["context_id"] != configured_patch["context_id"]
            or any(
                event[key] != configured_event[key]
                for key in ("round_id", "arrival_ns", "deadline_ns")
            )
        ):
            raise ValueError("manifest event differs from the generation configuration")
        patch_events[event["patch_id"]].append(event)

        detector_ref = event["detectors"]
        observable_ref = event["observables"]
        detector_shard = detector_artifact_to_shard.get(detector_ref["artifact_id"])
        observable_shard = observable_artifact_to_shard.get(
            observable_ref["artifact_id"]
        )
        if (
            detector_shard is None
            or observable_shard is None
            or detector_shard["shard_id"] != observable_shard["shard_id"]
        ):
            raise ValueError("event sample references do not identify one shard")
        shard = detector_shard
        shot_index = detector_ref["shot_index"]
        if observable_ref["shot_index"] != shot_index or shot_index >= shard["shots"]:
            raise ValueError(
                "event detector/observable shot indices differ or overflow"
            )
        if (
            configured_event["shard_id"] != shard["shard_id"]
            or configured_event["shot_index"] != shot_index
        ):
            raise ValueError("event sample differs from the generation configuration")
        expected_sample_id = f"{shard['shard_id']}/shot-{shot_index:06d}"
        if event["sample_id"] != expected_sample_id:
            raise ValueError("event sample_id is not canonical")
        sample_key = (shard["shard_id"], shot_index)
        if sample_key in used_samples:
            raise ValueError("one sampled shot is referenced by multiple events")
        used_samples.add(sample_key)
        for reference, kind, bytes_per_shot, bit_count in (
            (
                detector_ref,
                "packed-detector-samples",
                dimensions["detector_bytes_per_shot"],
                dimensions["detectors"],
            ),
            (
                observable_ref,
                "packed-observable-samples",
                dimensions["observable_bytes_per_shot"],
                dimensions["observables"],
            ),
        ):
            artifact = artifacts[reference["artifact_id"]]
            if artifact["kind"] != kind:
                raise ValueError("event sample reference has the wrong artifact kind")
            if (
                reference["byte_count"] != bytes_per_shot
                or reference["bit_count"] != bit_count
            ):
                raise ValueError("event sample reference has inconsistent dimensions")
            if reference["byte_offset"] != shot_index * bytes_per_shot:
                raise ValueError(
                    "event sample reference has a noncanonical byte offset"
                )
            start = reference["byte_offset"]
            end = start + reference["byte_count"]
            data = artifact_data[reference["artifact_id"]][start:end]
            if (
                len(data) != reference["byte_count"]
                or sha256_bytes(data) != reference["sha256"]
            ):
                raise ValueError("event sample slice checksum mismatch")
            check_padding(data, bit_count, event["event_id"])
    expected_samples = {
        (shard["shard_id"], shot_index)
        for shard in shards.values()
        for shot_index in range(shard["shots"])
    }
    if used_samples != expected_samples or len(manifest["events"]) != total_shots:
        raise ValueError("events do not cover every sampled shot exactly once")
    expected_event_order = [
        event["event_id"]
        for patch in configuration["trace"]["patches"]
        for event in patch["events"]
    ]
    if (
        event_ids != set(configured_events)
        or [event["event_id"] for event in manifest["events"]] != expected_event_order
    ):
        raise ValueError("manifest events differ from the generation configuration")
    for patch_id, events in patch_events.items():
        if not events:
            raise ValueError(f"patch has no events: {patch_id}")
        rounds = [event["round_id"] for event in events]
        arrivals = [event["arrival_ns"] for event in events]
        if rounds != list(range(rounds[0], rounds[0] + len(rounds))):
            raise ValueError(f"patch rounds are not contiguous: {patch_id}")
        if arrivals != sorted(arrivals):
            raise ValueError(f"patch arrivals are not ordered: {patch_id}")

    expected_trace_id = "sha256:" + sha256_bytes(
        canonical_bytes(trace_identity(manifest))
    )
    if manifest["trace_id"] != expected_trace_id:
        raise ValueError("trace_id does not match the canonical manifest identity")


def validate_stream_config(value: Any) -> dict[str, Any]:
    """Validate the compact format-2 generation configuration.

    Format 2 deliberately permits only one canonical contiguous shot range per
    patch/shard. This keeps configuration metadata proportional to shard count;
    every per-shot value is emitted to the event stream instead of JSON.
    """

    root = require_object(
        value,
        {"format", "experiment", "sampling", "trace", "evaluation"},
        "config",
    )
    if require_uint(root["format"], "config.format", 1) != STREAM_MANIFEST_FORMAT:
        raise ValueError("unsupported streamed config format")

    sampling = require_object(root["sampling"], {"shards"}, "config.sampling")
    if not isinstance(sampling["shards"], list) or not sampling["shards"]:
        raise ValueError("config.sampling.shards must be a nonempty array")
    shard_ids: set[str] = set()
    shard_seeds: set[int] = set()
    for index, raw_shard in enumerate(sampling["shards"]):
        path = f"config.sampling.shards[{index}]"
        shard = require_object(raw_shard, {"shard_id", "seed", "shots"}, path)
        shard_id = require_identifier(shard["shard_id"], f"{path}.shard_id")
        seed = require_uint(shard["seed"], f"{path}.seed")
        shots = require_uint(shard["shots"], f"{path}.shots", 1)
        if shard_id in shard_ids:
            raise ValueError(f"duplicate shard_id: {shard_id}")
        if seed in shard_seeds:
            raise ValueError(f"duplicate shard seed: {seed}")
        shard_ids.add(shard_id)
        shard_seeds.add(seed)
        shard["seed"] = seed
        shard["shots"] = shots

    trace = require_object(root["trace"], {"patches"}, "config.trace")
    if not isinstance(trace["patches"], list) or not trace["patches"]:
        raise ValueError("config.trace.patches must be a nonempty array")
    if len(trace["patches"]) != len(sampling["shards"]):
        raise ValueError("format-2 requires exactly one patch per shard")
    patch_ids: set[str] = set()
    context_ids: set[int] = set()
    for index, (raw_patch, shard) in enumerate(
        zip(trace["patches"], sampling["shards"], strict=True)
    ):
        path = f"config.trace.patches[{index}]"
        patch = require_object(
            raw_patch,
            {
                "patch_id",
                "context_id",
                "request_time_ns",
                "shard_id",
                "first_round_id",
                "first_arrival_ns",
                "arrival_stride_ns",
            },
            path,
        )
        patch_id = require_identifier(patch["patch_id"], f"{path}.patch_id")
        context_id = require_uint(patch["context_id"], f"{path}.context_id", 1)
        request_time = require_uint(patch["request_time_ns"], f"{path}.request_time_ns")
        shard_id = require_identifier(patch["shard_id"], f"{path}.shard_id")
        first_round = require_uint(patch["first_round_id"], f"{path}.first_round_id")
        first_arrival = require_uint(
            patch["first_arrival_ns"], f"{path}.first_arrival_ns"
        )
        stride = require_uint(patch["arrival_stride_ns"], f"{path}.arrival_stride_ns")
        if context_id >= 1 << 32:
            raise ValueError(f"{path}.context_id must fit in uint32")
        if first_round + shard["shots"] > 1 << 32:
            raise ValueError(f"{path} round range must fit in uint32")
        final_arrival = first_arrival + stride * (shard["shots"] - 1)
        if final_arrival + DEADLINE_NS >= 1 << 64:
            raise ValueError(f"{path} event times must fit in uint64")
        if first_arrival < request_time:
            raise ValueError(f"{path} first arrival precedes its request")
        if shard_id != shard["shard_id"]:
            raise ValueError("format-2 patch order and shard association must match")
        if patch_id in patch_ids or context_id in context_ids:
            raise ValueError("patch_id and context_id must each be unique")
        patch_ids.add(patch_id)
        context_ids.add(context_id)
        patch["context_id"] = context_id
        patch["request_time_ns"] = request_time
        patch["first_round_id"] = first_round
        patch["first_arrival_ns"] = first_arrival
        patch["arrival_stride_ns"] = stride

    # Reuse the format-1 checks for all frozen experiment/evaluator fields while
    # keeping the surrogate proportional to shard count, never shot count.
    compatibility_config = {
        "format": 1,
        "experiment": root["experiment"],
        "sampling": {
            "shards": [
                {
                    "shard_id": shard["shard_id"],
                    "seed": shard["seed"],
                    "shots": 1,
                }
                for shard in sampling["shards"]
            ]
        },
        "trace": {
            "patches": [
                {
                    "patch_id": patch["patch_id"],
                    "context_id": patch["context_id"],
                    "request_time_ns": patch["request_time_ns"],
                    "events": [
                        {
                            "event_id": f"{patch['patch_id']}/compatibility-shot",
                            "round_id": patch["first_round_id"],
                            "arrival_ns": patch["first_arrival_ns"],
                            "deadline_ns": patch["first_arrival_ns"] + DEADLINE_NS,
                            "shard_id": patch["shard_id"],
                            "shot_index": 0,
                        }
                    ],
                }
                for patch in trace["patches"]
            ]
        },
        "evaluation": root["evaluation"],
    }
    validate_config(compatibility_config)
    return root


def stream_trace_identity(manifest: dict[str, Any]) -> dict[str, Any]:
    return {key: value for key, value in manifest.items() if key != "trace_id"}


def add_stream_artifact(
    artifacts: list[dict[str, Any]],
    *,
    artifact_id: str,
    kind: str,
    relative_path: pathlib.PurePosixPath,
    stream: dict[str, Any],
) -> None:
    artifacts.append(
        {
            "artifact_id": artifact_id,
            "kind": kind,
            "path": relative_path.as_posix(),
        }
        | stream
    )


def _require_empty_output(output: pathlib.Path) -> None:
    if output.exists():
        if not output.is_dir() or any(output.iterdir()):
            raise ValueError(
                f"output directory must not exist or must be empty: {output}"
            )
    else:
        output.mkdir(parents=True)


def generate_format2(config_path: pathlib.Path, output: pathlib.Path) -> None:
    config = validate_stream_config(read_json(config_path))
    _require_empty_output(output)
    experiment = config["experiment"]
    circuit = generated_circuit(experiment)
    dem = generated_dem(circuit, experiment["detector_error_model"])
    detector_bytes = (circuit.num_detectors + 7) // 8
    observable_bytes = (circuit.num_observables + 7) // 8
    if circuit.num_detectors < 1 or circuit.num_observables < 1:
        raise ValueError("the generated memory circuit must have sample dimensions")
    if (
        dem.num_detectors != circuit.num_detectors
        or dem.num_observables != circuit.num_observables
    ):
        raise ValueError("circuit and detector error model dimensions differ")

    artifacts: list[dict[str, Any]] = []
    configuration_data = (
        json.dumps(config, sort_keys=True, indent=2, ensure_ascii=True) + "\n"
    ).encode("utf-8")
    add_artifact(
        artifacts,
        output,
        "generation-config",
        "generation-config",
        pathlib.PurePosixPath("artifacts/generation-config.json"),
        configuration_data,
    )
    add_artifact(
        artifacts,
        output,
        "stim-circuit",
        "stim-circuit",
        pathlib.PurePosixPath("artifacts/circuit.stim"),
        stim_text(circuit),
    )
    add_artifact(
        artifacts,
        output,
        "detector-error-model",
        "stim-detector-error-model",
        pathlib.PurePosixPath("artifacts/detector-error-model.dem"),
        stim_text(dem),
    )
    coordinates = [
        {
            "detector": detector,
            "coordinates": [float(value) for value in coordinates],
        }
        for detector, coordinates in sorted(circuit.get_detector_coordinates().items())
    ]
    add_artifact(
        artifacts,
        output,
        "detector-coordinates",
        "stim-detector-coordinates",
        pathlib.PurePosixPath("artifacts/detector-coordinates.json"),
        (json.dumps(coordinates, sort_keys=True, indent=2) + "\n").encode("utf-8"),
    )

    event_path = pathlib.PurePosixPath("artifacts/events.bin")
    event_writer = artifact_stream.FixedRecordWriter(
        output.joinpath(*event_path.parts), row_bytes=EVENT_RECORD.size
    )
    manifest_shards: list[dict[str, Any]] = []
    total_shots = 0
    try:
        for shard, patch in zip(
            config["sampling"]["shards"], config["trace"]["patches"], strict=True
        ):
            shard_id = shard["shard_id"]
            shots = shard["shots"]
            detector_id = f"detectors-{shard_id}"
            observable_id = f"observables-{shard_id}"
            detector_path = pathlib.PurePosixPath(f"artifacts/{shard_id}.detectors.b8")
            observable_path = pathlib.PurePosixPath(
                f"artifacts/{shard_id}.observables.b8"
            )
            detector_writer = artifact_stream.FixedRecordWriter(
                output.joinpath(*detector_path.parts), row_bytes=detector_bytes
            )
            observable_writer = artifact_stream.FixedRecordWriter(
                output.joinpath(*observable_path.parts), row_bytes=observable_bytes
            )
            sampler = circuit.compile_detector_sampler(seed=shard["seed"])
            try:
                for start in range(0, shots, STREAM_BATCH_SHOTS):
                    count = min(STREAM_BATCH_SHOTS, shots - start)
                    detector_samples, observable_samples = sampler.sample(
                        shots=count, separate_observables=True, bit_packed=True
                    )
                    if tuple(detector_samples.shape) != (count, detector_bytes):
                        raise ValueError(
                            "Stim returned unexpected detector sample dimensions"
                        )
                    if tuple(observable_samples.shape) != (count, observable_bytes):
                        raise ValueError(
                            "Stim returned unexpected observable sample dimensions"
                        )
                    detector_writer.write_rows(detector_samples)
                    observable_writer.write_rows(observable_samples)
                    event_data = bytearray(count * EVENT_RECORD.size)
                    for local_index in range(count):
                        shot_index = start + local_index
                        EVENT_RECORD.pack_into(
                            event_data,
                            local_index * EVENT_RECORD.size,
                            patch["first_round_id"] + shot_index,
                            patch["first_arrival_ns"]
                            + patch["arrival_stride_ns"] * shot_index,
                        )
                    event_writer.write_rows(event_data)
                detector_stream = detector_writer.finish()
                observable_stream = observable_writer.finish()
            finally:
                detector_writer.__exit__(None, None, None)
                observable_writer.__exit__(None, None, None)
            add_stream_artifact(
                artifacts,
                artifact_id=detector_id,
                kind="packed-detector-sample-stream",
                relative_path=detector_path,
                stream=detector_stream,
            )
            add_stream_artifact(
                artifacts,
                artifact_id=observable_id,
                kind="packed-observable-sample-stream",
                relative_path=observable_path,
                stream=observable_stream,
            )
            manifest_shards.append(
                {
                    "shard_id": shard_id,
                    "seed": shard["seed"],
                    "shots": shots,
                    "patch_id": patch["patch_id"],
                    "event_row_offset": total_shots,
                    "event_byte_offset": total_shots * EVENT_RECORD.size,
                    "detector_artifact_id": detector_id,
                    "observable_artifact_id": observable_id,
                }
            )
            total_shots += shots
        event_stream = event_writer.finish()
    finally:
        event_writer.__exit__(None, None, None)
    add_stream_artifact(
        artifacts,
        artifact_id="events",
        kind="stim-event-stream",
        relative_path=event_path,
        stream=event_stream,
    )

    workload_contract = dict(WORKLOAD_CONTRACT)
    workload_contract["stim_rounds_per_work_unit"] = experiment["rounds"]
    manifest: dict[str, Any] = {
        "$schema": STREAM_MANIFEST_SCHEMA_ID,
        "schema": MANIFEST_SCHEMA,
        "format": STREAM_MANIFEST_FORMAT,
        "trace_id": "pending",
        "generator": {
            "name": GENERATOR_NAME,
            "format": STREAM_GENERATOR_FORMAT,
            "stim_version": stim.__version__,
            "configuration_sha256": sha256_bytes(canonical_bytes(config)),
            "batch_shots": STREAM_BATCH_SHOTS,
        },
        "experiment": experiment,
        "workload_contract": workload_contract,
        "dimensions": {
            "qubits": circuit.num_qubits,
            "measurements": circuit.num_measurements,
            "detectors": circuit.num_detectors,
            "observables": circuit.num_observables,
            "detector_bytes_per_shot": detector_bytes,
            "observable_bytes_per_shot": observable_bytes,
        },
        "bit_ordering": BIT_ORDERING,
        "event_identity": EVENT_IDENTITY,
        "sample_offsets": SAMPLE_OFFSETS,
        "event_stream": {
            "artifact_id": "events",
            "encoding": EVENT_RECORD_ENCODING,
            "row_bytes": EVENT_RECORD.size,
        },
        "sampling": {"total_shots": total_shots, "shards": manifest_shards},
        "artifacts": artifacts,
        "patches": [
            {
                "patch_id": patch["patch_id"],
                "context_id": patch["context_id"],
                "request_time_ns": patch["request_time_ns"],
                "shard_id": patch["shard_id"],
            }
            for patch in config["trace"]["patches"]
        ],
    }
    manifest["trace_id"] = "sha256:" + sha256_bytes(
        canonical_bytes(stream_trace_identity(manifest))
    )
    write_json(output / "manifest.json", manifest)


def read_bounded_artifact(
    root: pathlib.Path,
    descriptor: dict[str, Any],
    *,
    maximum_bytes: int = 16 * 1024 * 1024,
) -> bytes:
    if descriptor["bytes"] > maximum_bytes:
        raise ValueError(
            f"bounded metadata artifact is too large: {descriptor['artifact_id']}"
        )
    relative = require_relative_path(
        descriptor["path"], f"artifact {descriptor['artifact_id']} path"
    )
    path = root.joinpath(*relative.parts)
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"artifact is missing: {descriptor['artifact_id']}")
    with path.open("rb") as source:
        data = source.read(maximum_bytes + 1)
    if len(data) != descriptor["bytes"] or sha256_bytes(data) != descriptor["sha256"]:
        raise ValueError(
            f"artifact size/checksum mismatch: {descriptor['artifact_id']}"
        )
    return data


def format2_artifact_paths(
    manifest_path: pathlib.Path, manifest: dict[str, Any]
) -> dict[str, tuple[dict[str, Any], pathlib.Path]]:
    result: dict[str, tuple[dict[str, Any], pathlib.Path]] = {}
    paths: set[str] = set()
    for descriptor in manifest["artifacts"]:
        artifact_id = descriptor["artifact_id"]
        if artifact_id in result or descriptor["path"] in paths:
            raise ValueError("artifact identities and paths must be unique")
        relative = require_relative_path(
            descriptor["path"], f"artifact {artifact_id} path"
        )
        result[artifact_id] = (
            descriptor,
            manifest_path.parent.joinpath(*relative.parts),
        )
        paths.add(descriptor["path"])
    return result


def iter_format2_events(
    manifest_path: pathlib.Path, manifest: dict[str, Any]
) -> Iterator[dict[str, Any]]:
    artifacts = format2_artifact_paths(manifest_path, manifest)
    event_descriptor, event_path = artifacts[manifest["event_stream"]["artifact_id"]]
    patches = {patch["shard_id"]: patch for patch in manifest["patches"]}
    dimensions = manifest["dimensions"]
    with event_path.open("rb") as source:
        for shard in manifest["sampling"]["shards"]:
            patch = patches[shard["shard_id"]]
            for batch_start in range(0, shard["shots"], STREAM_BATCH_SHOTS):
                batch_rows = min(STREAM_BATCH_SHOTS, shard["shots"] - batch_start)
                data = source.read(batch_rows * EVENT_RECORD.size)
                if len(data) != batch_rows * EVENT_RECORD.size:
                    raise ValueError("event stream ended before its declared row count")
                for batch_index in range(batch_rows):
                    shot_index = batch_start + batch_index
                    row_offset = shard["event_row_offset"] + shot_index
                    round_id, arrival_ns = EVENT_RECORD.unpack_from(
                        data, batch_index * EVENT_RECORD.size
                    )
                    sample_id = EVENT_IDENTITY["sample_id"].format(
                        shard_id=shard["shard_id"], shot_index=shot_index
                    )
                    event_id = EVENT_IDENTITY["event_id"].format(
                        patch_id=patch["patch_id"],
                        shard_id=shard["shard_id"],
                        shot_index=shot_index,
                    )
                    yield {
                        "event_id": event_id,
                        "sample_id": sample_id,
                        "patch_id": patch["patch_id"],
                        "context_id": patch["context_id"],
                        "round_id": round_id,
                        "arrival_ns": arrival_ns,
                        "deadline_ns": arrival_ns + DEADLINE_NS,
                        "event_row_offset": row_offset,
                        "event_byte_offset": row_offset * EVENT_RECORD.size,
                        "detectors": {
                            "artifact_id": shard["detector_artifact_id"],
                            "shot_index": shot_index,
                            "byte_offset": shot_index
                            * dimensions["detector_bytes_per_shot"],
                            "byte_count": dimensions["detector_bytes_per_shot"],
                            "bit_count": dimensions["detectors"],
                        },
                        "observables": {
                            "artifact_id": shard["observable_artifact_id"],
                            "shot_index": shot_index,
                            "byte_offset": shot_index
                            * dimensions["observable_bytes_per_shot"],
                            "byte_count": dimensions["observable_bytes_per_shot"],
                            "bit_count": dimensions["observables"],
                        },
                    }
        if source.read(1):
            raise ValueError("event stream has undeclared trailing bytes")
    if event_descriptor["rows"] != manifest["sampling"]["total_shots"]:
        raise ValueError("event stream row count differs from total shots")


def validate_manifest_format2(
    manifest_path: pathlib.Path,
    schema_path: pathlib.Path,
    expected_stim_version: str | None,
) -> None:
    manifest = read_json(manifest_path)
    schema = read_json(schema_path)
    jsonschema.Draft202012Validator.check_schema(schema)
    jsonschema.Draft202012Validator(schema).validate(manifest)
    if (
        manifest["$schema"] != STREAM_MANIFEST_SCHEMA_ID
        or manifest["schema"] != MANIFEST_SCHEMA
        or manifest["format"] != STREAM_MANIFEST_FORMAT
    ):
        raise ValueError("streamed manifest schema name or format is unsupported")
    generator = manifest["generator"]
    if (
        generator["name"] != GENERATOR_NAME
        or generator["format"] != STREAM_GENERATOR_FORMAT
        or generator["batch_shots"] != STREAM_BATCH_SHOTS
    ):
        raise ValueError("streamed manifest generator identity is unsupported")
    if (
        expected_stim_version is not None
        and generator["stim_version"] != expected_stim_version
    ):
        raise ValueError(
            "manifest Stim version differs from the expected pinned version"
        )
    if generator["stim_version"] != stim.__version__:
        raise ValueError("manifest Stim version differs from the validating runtime")
    if manifest["bit_ordering"] != BIT_ORDERING:
        raise ValueError("manifest bit ordering is not canonical")
    if manifest["sample_offsets"] != SAMPLE_OFFSETS:
        raise ValueError("manifest sample offset rules are not canonical")
    if manifest["event_identity"] != EVENT_IDENTITY or manifest["event_stream"] != {
        "artifact_id": "events",
        "encoding": EVENT_RECORD_ENCODING,
        "row_bytes": EVENT_RECORD.size,
    }:
        raise ValueError("manifest event stream contract is not canonical")
    workload_contract = dict(WORKLOAD_CONTRACT)
    workload_contract["stim_rounds_per_work_unit"] = manifest["experiment"]["rounds"]
    if manifest["workload_contract"] != workload_contract:
        raise ValueError("manifest workload contract is not canonical")
    if manifest["trace_id"] != "sha256:" + sha256_bytes(
        canonical_bytes(stream_trace_identity(manifest))
    ):
        raise ValueError("trace_id does not match the streamed manifest identity")

    artifacts = format2_artifact_paths(manifest_path, manifest)
    expected_static = {
        "generation-config": "generation-config",
        "stim-circuit": "stim-circuit",
        "detector-error-model": "stim-detector-error-model",
        "detector-coordinates": "stim-detector-coordinates",
    }
    static_data: dict[str, bytes] = {}
    for artifact_id, kind in expected_static.items():
        descriptor, _ = artifacts.get(artifact_id, ({}, pathlib.Path()))
        if descriptor.get("kind") != kind or "rows" in descriptor:
            raise ValueError(f"missing canonical bounded artifact: {artifact_id}")
        static_data[artifact_id] = read_bounded_artifact(
            manifest_path.parent, descriptor
        )
    configuration = validate_stream_config(
        json.loads(static_data["generation-config"].decode("utf-8"))
    )
    if (
        sha256_bytes(canonical_bytes(configuration))
        != generator["configuration_sha256"]
    ):
        raise ValueError("generation configuration checksum is inconsistent")
    if configuration["experiment"] != manifest["experiment"]:
        raise ValueError("generation configuration experiment differs from manifest")

    circuit = stim.Circuit(static_data["stim-circuit"].decode("utf-8"))
    expected_circuit = generated_circuit(manifest["experiment"])
    if stim_text(circuit) != stim_text(expected_circuit):
        raise ValueError("circuit artifact differs from the declared experiment")
    dem = stim.DetectorErrorModel(static_data["detector-error-model"].decode("utf-8"))
    expected_dem = generated_dem(
        expected_circuit, manifest["experiment"]["detector_error_model"]
    )
    if stim_text(dem) != stim_text(expected_dem):
        raise ValueError("DEM artifact differs from the declared circuit/options")
    dimensions = manifest["dimensions"]
    expected_dimensions = {
        "qubits": circuit.num_qubits,
        "measurements": circuit.num_measurements,
        "detectors": circuit.num_detectors,
        "observables": circuit.num_observables,
        "detector_bytes_per_shot": (circuit.num_detectors + 7) // 8,
        "observable_bytes_per_shot": (circuit.num_observables + 7) // 8,
    }
    if dimensions != expected_dimensions:
        raise ValueError("manifest dimensions differ from the circuit")
    expected_coordinates = [
        {
            "detector": detector,
            "coordinates": [float(value) for value in coordinates],
        }
        for detector, coordinates in sorted(circuit.get_detector_coordinates().items())
    ]
    if (
        json.loads(static_data["detector-coordinates"].decode("utf-8"))
        != expected_coordinates
    ):
        raise ValueError("detector-coordinate artifact differs from the circuit")

    configured_shards = configuration["sampling"]["shards"]
    configured_patches = configuration["trace"]["patches"]
    shards = manifest["sampling"]["shards"]
    if len(shards) != len(configured_shards) or len(manifest["patches"]) != len(shards):
        raise ValueError("streamed manifest shard/patch metadata differs from config")
    expected_artifact_ids = set(expected_static) | {"events"}
    total_shots = 0
    for index, (shard, configured_shard, patch, configured_patch) in enumerate(
        zip(
            shards,
            configured_shards,
            manifest["patches"],
            configured_patches,
            strict=True,
        )
    ):
        detector_id = f"detectors-{shard['shard_id']}"
        observable_id = f"observables-{shard['shard_id']}"
        expected_shard = {
            "shard_id": configured_shard["shard_id"],
            "seed": configured_shard["seed"],
            "shots": configured_shard["shots"],
            "patch_id": configured_patch["patch_id"],
            "event_row_offset": total_shots,
            "event_byte_offset": total_shots * EVENT_RECORD.size,
            "detector_artifact_id": detector_id,
            "observable_artifact_id": observable_id,
        }
        expected_patch = {
            "patch_id": configured_patch["patch_id"],
            "context_id": configured_patch["context_id"],
            "request_time_ns": configured_patch["request_time_ns"],
            "shard_id": configured_patch["shard_id"],
        }
        if shard != expected_shard or patch != expected_patch:
            raise ValueError(
                f"streamed shard/patch association differs at index {index}"
            )
        expected_artifact_ids.update({detector_id, observable_id})
        for artifact_id, kind, row_bytes in (
            (
                detector_id,
                "packed-detector-sample-stream",
                dimensions["detector_bytes_per_shot"],
            ),
            (
                observable_id,
                "packed-observable-sample-stream",
                dimensions["observable_bytes_per_shot"],
            ),
        ):
            descriptor, path = artifacts.get(artifact_id, ({}, pathlib.Path()))
            if (
                descriptor.get("kind") != kind
                or descriptor.get("rows") != shard["shots"]
                or descriptor.get("row_bytes") != row_bytes
                or descriptor.get("chunk_rows") != STREAM_BATCH_SHOTS
            ):
                raise ValueError("sample stream descriptor is inconsistent")
            artifact_stream.validate_fixed_stream(path, descriptor)
        sampler = expected_circuit.compile_detector_sampler(seed=shard["seed"])
        detector_path = artifacts[detector_id][1]
        observable_path = artifacts[observable_id][1]
        with (
            detector_path.open("rb") as detector_source,
            observable_path.open("rb") as observable_source,
        ):
            for start in range(0, shard["shots"], STREAM_BATCH_SHOTS):
                count = min(STREAM_BATCH_SHOTS, shard["shots"] - start)
                expected_detectors, expected_observables = sampler.sample(
                    shots=count, separate_observables=True, bit_packed=True
                )
                detector_data = detector_source.read(
                    count * dimensions["detector_bytes_per_shot"]
                )
                observable_data = observable_source.read(
                    count * dimensions["observable_bytes_per_shot"]
                )
                if detector_data != expected_detectors.tobytes(
                    order="C"
                ) or observable_data != expected_observables.tobytes(order="C"):
                    raise ValueError(
                        "packed samples differ from deterministic fixed-batch replay"
                    )
            if detector_source.read(1) or observable_source.read(1):
                raise ValueError("sample stream has undeclared trailing bytes")
        total_shots += shard["shots"]
    if total_shots != manifest["sampling"]["total_shots"]:
        raise ValueError("sampling total_shots is inconsistent")
    if set(artifacts) != expected_artifact_ids:
        raise ValueError("streamed manifest contains missing or unknown artifacts")

    event_descriptor, event_path = artifacts["events"]
    if (
        event_descriptor["kind"] != "stim-event-stream"
        or event_descriptor["rows"] != total_shots
        or event_descriptor["row_bytes"] != EVENT_RECORD.size
        or event_descriptor["chunk_rows"] != STREAM_BATCH_SHOTS
    ):
        raise ValueError("event stream descriptor is inconsistent")
    artifact_stream.validate_fixed_stream(event_path, event_descriptor)
    event_count = 0
    for event, (shard, patch) in zip(
        iter_format2_events(manifest_path, manifest),
        (
            (shard, patch)
            for shard, patch in zip(shards, configured_patches, strict=True)
            for _ in range(shard["shots"])
        ),
        strict=True,
    ):
        shot_index = event_count - shard["event_row_offset"]
        expected_round = patch["first_round_id"] + shot_index
        expected_arrival = (
            patch["first_arrival_ns"] + patch["arrival_stride_ns"] * shot_index
        )
        if (
            event["round_id"] != expected_round
            or event["arrival_ns"] != expected_arrival
            or event["deadline_ns"] - event["arrival_ns"] != DEADLINE_NS
            or event["arrival_ns"] < patch["request_time_ns"]
        ):
            raise ValueError("event stream row differs from its compact schedule")
        event_count += 1
    if event_count != total_shots:
        raise ValueError("event stream does not cover every shot exactly once")


def generate(config_path: pathlib.Path, output: pathlib.Path) -> None:
    raw = read_json(config_path)
    if not isinstance(raw, dict):
        raise ValueError("config must be an object")
    if raw.get("format") == MANIFEST_FORMAT:
        generate_format1(config_path, output)
    elif raw.get("format") == STREAM_MANIFEST_FORMAT:
        generate_format2(config_path, output)
    else:
        raise ValueError("unsupported config format")


def validate_manifest(
    manifest_path: pathlib.Path,
    schema_path: pathlib.Path,
    expected_stim_version: str | None,
) -> None:
    manifest = read_json(manifest_path)
    if manifest.get("format") == MANIFEST_FORMAT:
        validate_manifest_format1(manifest_path, schema_path, expected_stim_version)
    elif manifest.get("format") == STREAM_MANIFEST_FORMAT:
        validate_manifest_format2(manifest_path, schema_path, expected_stim_version)
    else:
        raise ValueError("unsupported trace manifest format")


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="qshell-stim-trace", description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    generate_parser = subparsers.add_parser("generate", help="generate a trace corpus")
    generate_parser.add_argument("--config", required=True, type=pathlib.Path)
    generate_parser.add_argument("--output", required=True, type=pathlib.Path)
    validate_parser = subparsers.add_parser("validate", help="validate a trace corpus")
    validate_parser.add_argument("--manifest", required=True, type=pathlib.Path)
    validate_parser.add_argument("--schema", required=True, type=pathlib.Path)
    validate_parser.add_argument("--expected-stim-version")
    return parser.parse_args(list(argv))


def main(argv: Iterable[str] = sys.argv[1:]) -> int:
    args = parse_args(argv)
    try:
        if args.command == "generate":
            generate(args.config, args.output)
        else:
            validate_manifest(args.manifest, args.schema, args.expected_stim_version)
    except (
        ValueError,
        KeyError,
        OSError,
        jsonschema.SchemaError,
        jsonschema.ValidationError,
    ) as error:
        print(f"{GENERATOR_NAME}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
