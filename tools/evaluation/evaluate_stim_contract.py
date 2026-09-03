#!/usr/bin/env python3
"""Build and assess versioned decoder evidence for QShell Stim traces."""

from __future__ import annotations

import argparse
import hashlib
import itertools
import json
import math
import pathlib
import re
import sys
from collections.abc import Iterable
from typing import Any

import jsonschema
import numpy as np
import pymatching
import scipy.stats
import stim

import artifact_stream
import generate_stim_trace as trace_generator

REFERENCE_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-reference-predictions-1.json"
)
REFERENCE_SCHEMA_NAME = "qshell-reference-observable-predictions"
STREAM_REFERENCE_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-reference-predictions-2.json"
)
STREAM_REFERENCE_FORMAT = 2
STREAM_PREDICTION_IDENTITY = {
    "scheme": "trace-shard-shot-v1",
    "event_identity": "inherited-from-trace-shard-and-shot",
    "stream_order": "manifest-shard-order-then-shot-index",
    "offset_rule": "byte_offset=shot_index*observable_bytes_per_shot",
}
MAPPING_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-decoder-mapping-1.json"
)
MAPPING_SCHEMA_NAME = "qshell-decoder-mapping-artifact"
OUTCOMES_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-decoder-outcomes-1.json"
)
OUTCOMES_SCHEMA_NAME = "qshell-decoder-observable-outcomes"
TIMINGS_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-correction-timings-1.json"
)
TIMINGS_SCHEMA_NAME = "qshell-complete-correction-timings"
METRICS_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-logical-metrics-1.json"
)
METRICS_SCHEMA_NAME = "qshell-logical-failure-metrics"
FORMAT = 1
PYMATCHING_SOURCE_SHA256 = (
    "dac1afab0a190a003a3689a18c3afc5c99a5beaa6a099d79e3d4c8b24c1fa7c5"
)
PYMATCHING_STIM_REVISION = "1320ad7eac7de34d2e9c70daa44fbc6d84174450"
REFERENCE_ALGORITHM = "minimum-weight-perfect-matching"
REFERENCE_CORRELATIONS = False
DETECTOR_MAPPING_INTERFACE = "stim-detectors-to-native-request/v1"
CORRECTION_MAPPING_INTERFACE = "native-correction-to-stim-observables/v1"
OBSERVABLE_ENCODING = "packed-little-endian-bits"
TIMING_BOUNDARY = {
    "start": "final-syndrome-available",
    "completion": "complete-correction-usable",
    "deadline_ns": 1000,
    "late_rule": "completion-at-or-after-deadline-is-late",
}
HEX_PATTERN = re.compile(r"^[0-9a-f]*$")


def canonical_bytes(value: Any) -> bytes:
    return json.dumps(
        value, sort_keys=True, separators=(",", ":"), ensure_ascii=True
    ).encode("utf-8")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def identity(value: dict[str, Any], key: str) -> str:
    content = {field: item for field, item in value.items() if field != key}
    return "sha256:" + sha256_bytes(canonical_bytes(content))


def read_json(path: pathlib.Path, subject: str) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError(f"failed to read {subject} {path}: {error}") from error
    if not isinstance(value, dict):
        raise ValueError(f"{subject} must be a JSON object")
    return value


def write_json(path: pathlib.Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(value, sort_keys=True, indent=2, ensure_ascii=True) + "\n",
        encoding="utf-8",
    )


def validate_schema(
    value: dict[str, Any], schema_path: pathlib.Path, subject: str
) -> None:
    schema = read_json(schema_path, f"{subject} schema")
    jsonschema.Draft202012Validator.check_schema(schema)
    try:
        jsonschema.Draft202012Validator(schema).validate(value)
    except jsonschema.ValidationError as error:
        location = ".".join(str(component) for component in error.absolute_path)
        suffix = f" at {location}" if location else ""
        raise ValueError(f"invalid {subject}{suffix}: {error.message}") from error


def require_output_directory(output: pathlib.Path) -> None:
    if output.exists():
        if not output.is_dir() or any(output.iterdir()):
            raise ValueError(
                f"output directory must not exist or must be empty: {output}"
            )
    else:
        output.mkdir(parents=True)


def require_relative_path(value: str, subject: str) -> pathlib.PurePosixPath:
    if not isinstance(value, str) or not value:
        raise ValueError(f"{subject} must be a nonempty relative path")
    result = pathlib.PurePosixPath(value)
    if (
        result.is_absolute()
        or "." in result.parts
        or ".." in result.parts
        or result.as_posix() != value
    ):
        raise ValueError(f"{subject} must be a normalized relative path")
    return result


def artifact_data(
    root: pathlib.Path, descriptors: list[dict[str, Any]], subject: str
) -> dict[str, bytes]:
    result: dict[str, bytes] = {}
    paths: set[str] = set()
    for descriptor in descriptors:
        artifact_id = descriptor["artifact_id"]
        if artifact_id in result or descriptor["path"] in paths:
            raise ValueError(f"{subject} artifact identities and paths must be unique")
        paths.add(descriptor["path"])
        relative = require_relative_path(
            descriptor["path"], f"{subject} artifact {artifact_id} path"
        )
        path = root.joinpath(*relative.parts)
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"{subject} artifact is missing: {artifact_id}")
        data = path.read_bytes()
        if (
            len(data) != descriptor["bytes"]
            or sha256_bytes(data) != descriptor["sha256"]
        ):
            raise ValueError(f"{subject} artifact checksum differs: {artifact_id}")
        result[artifact_id] = data
    return result


def artifact_descriptors(manifest: dict[str, Any]) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    for descriptor in manifest["artifacts"]:
        artifact_id = descriptor["artifact_id"]
        if artifact_id in result:
            raise ValueError(f"duplicate trace artifact: {artifact_id}")
        result[artifact_id] = descriptor
    return result


def trace_artifact_bytes(
    trace_path: pathlib.Path, trace: dict[str, Any]
) -> dict[str, bytes]:
    return artifact_data(trace_path.parent, trace["artifacts"], "trace")


def load_trace(
    trace_path: pathlib.Path, trace_schema_path: pathlib.Path
) -> tuple[dict[str, Any], dict[str, bytes]]:
    trace_generator.validate_manifest(
        trace_path, trace_schema_path, trace_generator.stim.__version__
    )
    trace = read_json(trace_path, "trace manifest")
    return trace, trace_artifact_bytes(trace_path, trace)


EVENT_IDENTITY_FIELDS = (
    "event_id",
    "sample_id",
    "patch_id",
    "context_id",
    "round_id",
)


def expected_event_identity(event: dict[str, Any]) -> dict[str, Any]:
    return {field: event[field] for field in EVENT_IDENTITY_FIELDS}


def event_identity_key(event: dict[str, Any], subject: str) -> tuple[Any, ...]:
    try:
        return tuple(event[field] for field in EVENT_IDENTITY_FIELDS)
    except KeyError as error:
        raise ValueError(
            f"{subject} is missing stable identity field {error}"
        ) from error


def index_events(
    events: list[dict[str, Any]], subject: str
) -> dict[tuple[Any, ...], dict[str, Any]]:
    result: dict[tuple[Any, ...], dict[str, Any]] = {}
    for event in events:
        if not isinstance(event, dict):
            raise ValueError(f"{subject} contains a non-object event")
        key = event_identity_key(event, subject)
        if key in result:
            raise ValueError(f"{subject} contains a duplicate stable event identity")
        result[key] = event
    return result


def join_events(
    trace_events: list[dict[str, Any]],
    records: list[dict[str, Any]],
    subject: str,
) -> dict[tuple[Any, ...], dict[str, Any]]:
    expected = index_events(trace_events, "trace")
    indexed = index_events(records, subject)
    if indexed.keys() != expected.keys():
        raise ValueError(f"{subject} stable event identities differ from the trace")
    return indexed


def trace_binding(trace: dict[str, Any]) -> dict[str, Any]:
    artifacts = artifact_descriptors(trace)
    return {
        "circuit_family": trace["experiment"]["circuit_family"],
        "basis": trace["experiment"]["basis"],
        "distance": trace["experiment"]["distance"],
        "rounds": trace["experiment"]["rounds"],
        "circuit_sha256": artifacts["stim-circuit"]["sha256"],
        "detector_error_model_sha256": artifacts["detector-error-model"]["sha256"],
        "detector_coordinates_sha256": artifacts["detector-coordinates"]["sha256"],
        "detectors": trace["dimensions"]["detectors"],
        "observables": trace["dimensions"]["observables"],
        "detector_encoding": OBSERVABLE_ENCODING,
        "observable_encoding": OBSERVABLE_ENCODING,
    }


def matching_dem_options(trace: dict[str, Any]) -> dict[str, Any]:
    result = dict(trace["experiment"]["detector_error_model"])
    result["decompose_errors"] = True
    return result


def decode_packed_detectors(
    matching: pymatching.Matching,
    detector_data: bytes,
    shots: int,
    detector_bits: int,
    detector_bytes: int,
    observable_bits: int,
    chunk_shots: int = 65536,
) -> bytes:
    expected_size = shots * detector_bytes
    if len(detector_data) != expected_size:
        raise ValueError("packed detector artifact has an inconsistent size")
    observable_bytes = (observable_bits + 7) // 8
    packed_predictions = bytearray(shots * observable_bytes)
    packed = np.frombuffer(detector_data, dtype=np.uint8).reshape(shots, detector_bytes)
    for start in range(0, shots, chunk_shots):
        stop = min(shots, start + chunk_shots)
        detectors = np.unpackbits(
            packed[start:stop], axis=1, count=detector_bits, bitorder="little"
        )
        predictions = np.asarray(matching.decode_batch(detectors), dtype=np.uint8)
        if predictions.ndim == 1:
            predictions = predictions.reshape(stop - start, 1)
        if predictions.shape != (stop - start, observable_bits):
            raise ValueError("PyMatching returned inconsistent observable dimensions")
        if np.any((predictions != 0) & (predictions != 1)):
            raise ValueError("PyMatching returned a non-binary observable prediction")
        encoded = np.packbits(predictions, axis=1, bitorder="little").tobytes(order="C")
        expected_chunk_size = (stop - start) * observable_bytes
        if len(encoded) != expected_chunk_size:
            raise ValueError("packed PyMatching predictions have an inconsistent size")
        offset = start * observable_bytes
        packed_predictions[offset : offset + expected_chunk_size] = encoded
    return bytes(packed_predictions)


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


def build_matching(
    trace: dict[str, Any], trace_artifacts: dict[str, bytes]
) -> tuple[stim.DetectorErrorModel, pymatching.Matching]:
    circuit = stim.Circuit(trace_artifacts["stim-circuit"].decode("utf-8"))
    options = matching_dem_options(trace)
    dem = trace_generator.generated_dem(circuit, options)
    matching = pymatching.Matching.from_detector_error_model(
        dem, enable_correlations=REFERENCE_CORRELATIONS
    )
    if matching.num_detectors != trace["dimensions"]["detectors"]:
        raise ValueError("PyMatching detector count differs from the trace")
    if matching.num_fault_ids != trace["dimensions"]["observables"]:
        raise ValueError("PyMatching observable count differs from the trace")
    return dem, matching


def generate_reference_format1(
    trace_path: pathlib.Path,
    trace_schema_path: pathlib.Path,
    reference_schema_path: pathlib.Path,
    output: pathlib.Path,
) -> None:
    trace, trace_artifacts = load_trace(trace_path, trace_schema_path)
    require_output_directory(output)
    dem, matching = build_matching(trace, trace_artifacts)
    dem_data = trace_generator.stim_text(dem)
    dimensions = trace["dimensions"]
    trace_artifacts_by_id = artifact_descriptors(trace)

    artifacts: list[dict[str, Any]] = []
    add_artifact(
        artifacts,
        output,
        "pymatching-detector-error-model",
        "pymatching-detector-error-model",
        pathlib.PurePosixPath("artifacts/pymatching-detector-error-model.dem"),
        dem_data,
    )

    reference_shards: list[dict[str, Any]] = []
    predictions_by_shard: dict[str, bytes] = {}
    for shard in trace["sampling"]["shards"]:
        shard_id = shard["shard_id"]
        detector_data = trace_artifacts[shard["detector_artifact_id"]]
        predictions = decode_packed_detectors(
            matching,
            detector_data,
            shard["shots"],
            dimensions["detectors"],
            dimensions["detector_bytes_per_shot"],
            dimensions["observables"],
        )
        prediction_artifact_id = f"predictions-{shard_id}"
        add_artifact(
            artifacts,
            output,
            prediction_artifact_id,
            "packed-reference-observable-predictions",
            pathlib.PurePosixPath(f"artifacts/{shard_id}.predictions.b8"),
            predictions,
        )
        predictions_by_shard[shard_id] = predictions
        reference_shards.append(
            {
                "shard_id": shard_id,
                "shots": shard["shots"],
                "detector_artifact_id": shard["detector_artifact_id"],
                "prediction_artifact_id": prediction_artifact_id,
            }
        )

    trace_detector_to_shard = {
        shard["detector_artifact_id"]: shard for shard in trace["sampling"]["shards"]
    }
    reference_shards_by_id = {shard["shard_id"]: shard for shard in reference_shards}
    prediction_events: list[dict[str, Any]] = []
    observable_bytes = dimensions["observable_bytes_per_shot"]
    for event in trace["events"]:
        trace_shard = trace_detector_to_shard[event["detectors"]["artifact_id"]]
        shard_id = trace_shard["shard_id"]
        shot_index = event["detectors"]["shot_index"]
        offset = shot_index * observable_bytes
        prediction = predictions_by_shard[shard_id][offset : offset + observable_bytes]
        prediction_events.append(
            expected_event_identity(event)
            | {
                "prediction": {
                    "artifact_id": reference_shards_by_id[shard_id][
                        "prediction_artifact_id"
                    ],
                    "shot_index": shot_index,
                    "byte_offset": offset,
                    "byte_count": observable_bytes,
                    "bit_count": dimensions["observables"],
                    "sha256": sha256_bytes(prediction),
                }
            }
        )

    reference: dict[str, Any] = {
        "$schema": REFERENCE_SCHEMA_ID,
        "schema": REFERENCE_SCHEMA_NAME,
        "format": FORMAT,
        "reference_id": "pending",
        "trace": {
            "trace_id": trace["trace_id"],
            "manifest_sha256": sha256_bytes(trace_path.read_bytes()),
            "circuit_sha256": trace_artifacts_by_id["stim-circuit"]["sha256"],
            "source_detector_error_model_sha256": trace_artifacts_by_id[
                "detector-error-model"
            ]["sha256"],
        },
        "decoder": {
            "name": "pymatching",
            "version": pymatching.__version__,
            "algorithm": REFERENCE_ALGORITHM,
            "enable_correlations": REFERENCE_CORRELATIONS,
            "source_sha256": PYMATCHING_SOURCE_SHA256,
            "embedded_stim_revision": PYMATCHING_STIM_REVISION,
            "matching_dem_options": matching_dem_options(trace),
        },
        "dimensions": {
            "detectors": dimensions["detectors"],
            "observables": dimensions["observables"],
            "observable_bytes_per_shot": observable_bytes,
            "encoding": OBSERVABLE_ENCODING,
        },
        "sampling": {
            "total_shots": trace["sampling"]["total_shots"],
            "shards": reference_shards,
        },
        "artifacts": artifacts,
        "predictions": prediction_events,
    }
    reference["reference_id"] = identity(reference, "reference_id")
    write_json(output / "manifest.json", reference)
    validate_reference_format1(
        trace_path,
        trace_schema_path,
        output / "manifest.json",
        reference_schema_path,
    )


def checked_sample_slice(
    reference: dict[str, Any],
    artifacts: dict[str, bytes],
    sample: dict[str, Any],
    expected_kind: str,
) -> bytes:
    descriptors = {item["artifact_id"]: item for item in reference["artifacts"]}
    descriptor = descriptors.get(sample["artifact_id"])
    if descriptor is None or descriptor["kind"] != expected_kind:
        raise ValueError("sample references an incompatible artifact")
    start = sample["byte_offset"]
    stop = start + sample["byte_count"]
    data = artifacts[sample["artifact_id"]][start:stop]
    if len(data) != sample["byte_count"] or sha256_bytes(data) != sample["sha256"]:
        raise ValueError("sample slice checksum differs")
    check_packed_bits(data, sample["bit_count"], "sample")
    return data


def check_packed_bits(data: bytes, bit_count: int, subject: str) -> None:
    expected_bytes = (bit_count + 7) // 8
    if len(data) != expected_bytes:
        raise ValueError(f"{subject} packed byte count differs")
    remainder = bit_count % 8
    if remainder and data and data[-1] & ~((1 << remainder) - 1):
        raise ValueError(f"{subject} has nonzero padding bits")


def validate_reference_format1(
    trace_path: pathlib.Path,
    trace_schema_path: pathlib.Path,
    reference_path: pathlib.Path,
    reference_schema_path: pathlib.Path,
) -> dict[str, Any]:
    trace, trace_artifacts = load_trace(trace_path, trace_schema_path)
    reference = read_json(reference_path, "reference prediction manifest")
    validate_schema(reference, reference_schema_path, "reference prediction manifest")
    if (
        reference["$schema"] != REFERENCE_SCHEMA_ID
        or reference["schema"] != REFERENCE_SCHEMA_NAME
        or reference["format"] != FORMAT
        or reference["reference_id"] != identity(reference, "reference_id")
    ):
        raise ValueError("reference prediction identity is invalid")
    trace_descriptors = artifact_descriptors(trace)
    expected_trace = {
        "trace_id": trace["trace_id"],
        "manifest_sha256": sha256_bytes(trace_path.read_bytes()),
        "circuit_sha256": trace_descriptors["stim-circuit"]["sha256"],
        "source_detector_error_model_sha256": trace_descriptors["detector-error-model"][
            "sha256"
        ],
    }
    if reference["trace"] != expected_trace:
        raise ValueError("reference predictions bind a different trace")
    expected_decoder = {
        "name": "pymatching",
        "version": pymatching.__version__,
        "algorithm": REFERENCE_ALGORITHM,
        "enable_correlations": REFERENCE_CORRELATIONS,
        "source_sha256": PYMATCHING_SOURCE_SHA256,
        "embedded_stim_revision": PYMATCHING_STIM_REVISION,
        "matching_dem_options": matching_dem_options(trace),
    }
    if reference["decoder"] != expected_decoder:
        raise ValueError("reference decoder contract differs from pinned PyMatching")
    dimensions = trace["dimensions"]
    expected_dimensions = {
        "detectors": dimensions["detectors"],
        "observables": dimensions["observables"],
        "observable_bytes_per_shot": dimensions["observable_bytes_per_shot"],
        "encoding": OBSERVABLE_ENCODING,
    }
    if reference["dimensions"] != expected_dimensions:
        raise ValueError("reference prediction dimensions differ from the trace")

    reference_artifacts = artifact_data(
        reference_path.parent, reference["artifacts"], "reference"
    )
    descriptors = {item["artifact_id"]: item for item in reference["artifacts"]}
    dem, matching = build_matching(trace, trace_artifacts)
    expected_dem_data = trace_generator.stim_text(dem)
    dem_descriptor = descriptors.get("pymatching-detector-error-model")
    if (
        dem_descriptor is None
        or dem_descriptor["kind"] != "pymatching-detector-error-model"
        or reference_artifacts["pymatching-detector-error-model"] != expected_dem_data
    ):
        raise ValueError("reference matching DEM differs from the frozen circuit")

    trace_shards = {shard["shard_id"]: shard for shard in trace["sampling"]["shards"]}
    reference_shards: dict[str, dict[str, Any]] = {}
    expected_artifact_ids = {"pymatching-detector-error-model"}
    for shard in reference["sampling"]["shards"]:
        shard_id = shard["shard_id"]
        trace_shard = trace_shards.get(shard_id)
        descriptor = descriptors.get(shard["prediction_artifact_id"])
        if (
            shard_id in reference_shards
            or trace_shard is None
            or shard["shots"] != trace_shard["shots"]
            or shard["detector_artifact_id"] != trace_shard["detector_artifact_id"]
            or descriptor is None
            or descriptor["kind"] != "packed-reference-observable-predictions"
        ):
            raise ValueError("reference shard association is invalid")
        expected_predictions = decode_packed_detectors(
            matching,
            trace_artifacts[trace_shard["detector_artifact_id"]],
            trace_shard["shots"],
            dimensions["detectors"],
            dimensions["detector_bytes_per_shot"],
            dimensions["observables"],
        )
        if reference_artifacts[shard["prediction_artifact_id"]] != expected_predictions:
            raise ValueError("reference predictions differ from pinned PyMatching")
        reference_shards[shard_id] = shard
        expected_artifact_ids.add(shard["prediction_artifact_id"])
    if (
        set(reference_shards) != set(trace_shards)
        or set(reference_artifacts) != expected_artifact_ids
        or reference["sampling"]["total_shots"] != trace["sampling"]["total_shots"]
    ):
        raise ValueError("reference sampling coverage differs from the trace")

    trace_detector_to_shard = {
        shard["detector_artifact_id"]: shard for shard in trace_shards.values()
    }
    predictions_by_event = join_events(
        trace["events"], reference["predictions"], "reference predictions"
    )
    for trace_event in trace["events"]:
        prediction = predictions_by_event[
            event_identity_key(trace_event, "trace prediction event")
        ]
        trace_shard = trace_detector_to_shard[trace_event["detectors"]["artifact_id"]]
        expected_shard = reference_shards[trace_shard["shard_id"]]
        sample = prediction["prediction"]
        if (
            sample["artifact_id"] != expected_shard["prediction_artifact_id"]
            or sample["shot_index"] != trace_event["detectors"]["shot_index"]
            or sample["byte_offset"]
            != sample["shot_index"] * dimensions["observable_bytes_per_shot"]
            or sample["byte_count"] != dimensions["observable_bytes_per_shot"]
            or sample["bit_count"] != dimensions["observables"]
        ):
            raise ValueError("reference prediction sample association is invalid")
        checked_sample_slice(
            reference,
            reference_artifacts,
            sample,
            "packed-reference-observable-predictions",
        )
    return reference


def _build_stream_matching(
    trace_path: pathlib.Path, trace: dict[str, Any]
) -> tuple[stim.DetectorErrorModel, pymatching.Matching]:
    artifacts = trace_generator.format2_artifact_paths(trace_path, trace)
    circuit_descriptor, _ = artifacts["stim-circuit"]
    circuit = stim.Circuit(
        trace_generator.read_bounded_artifact(
            trace_path.parent, circuit_descriptor
        ).decode("utf-8")
    )
    dem = trace_generator.generated_dem(circuit, matching_dem_options(trace))
    matching = pymatching.Matching.from_detector_error_model(
        dem, enable_correlations=REFERENCE_CORRELATIONS
    )
    if matching.num_detectors != trace["dimensions"]["detectors"]:
        raise ValueError("PyMatching detector count differs from the trace")
    if matching.num_fault_ids != trace["dimensions"]["observables"]:
        raise ValueError("PyMatching observable count differs from the trace")
    return dem, matching


def generate_reference_format2(
    trace_path: pathlib.Path,
    trace_schema_path: pathlib.Path,
    reference_schema_path: pathlib.Path,
    output: pathlib.Path,
) -> None:
    trace_generator.validate_manifest(
        trace_path, trace_schema_path, trace_generator.stim.__version__
    )
    trace = read_json(trace_path, "trace manifest")
    if trace["format"] != trace_generator.STREAM_MANIFEST_FORMAT:
        raise ValueError("streamed reference requires a format-2 trace")
    require_output_directory(output)
    dem, matching = _build_stream_matching(trace_path, trace)
    dimensions = trace["dimensions"]
    trace_artifacts = trace_generator.format2_artifact_paths(trace_path, trace)
    trace_descriptors = {
        artifact_id: descriptor
        for artifact_id, (descriptor, _) in trace_artifacts.items()
    }

    artifacts: list[dict[str, Any]] = []
    add_artifact(
        artifacts,
        output,
        "pymatching-detector-error-model",
        "pymatching-detector-error-model",
        pathlib.PurePosixPath("artifacts/pymatching-detector-error-model.dem"),
        trace_generator.stim_text(dem),
    )
    reference_shards: list[dict[str, Any]] = []
    for trace_shard in trace["sampling"]["shards"]:
        shard_id = trace_shard["shard_id"]
        prediction_id = f"predictions-{shard_id}"
        prediction_path = pathlib.PurePosixPath(f"artifacts/{shard_id}.predictions.b8")
        writer = artifact_stream.FixedRecordWriter(
            output.joinpath(*prediction_path.parts),
            row_bytes=dimensions["observable_bytes_per_shot"],
        )
        detector_descriptor, detector_path = trace_artifacts[
            trace_shard["detector_artifact_id"]
        ]
        try:
            for _, detector_data in artifact_stream.iter_fixed_batches(
                detector_path,
                row_bytes=dimensions["detector_bytes_per_shot"],
                rows=trace_shard["shots"],
                batch_rows=trace_generator.STREAM_BATCH_SHOTS,
            ):
                shots = len(detector_data) // dimensions["detector_bytes_per_shot"]
                predictions = decode_packed_detectors(
                    matching,
                    detector_data,
                    shots,
                    dimensions["detectors"],
                    dimensions["detector_bytes_per_shot"],
                    dimensions["observables"],
                    chunk_shots=trace_generator.STREAM_BATCH_SHOTS,
                )
                writer.write_rows(predictions)
            prediction_stream = writer.finish()
        finally:
            writer.__exit__(None, None, None)
        if detector_descriptor["rows"] != prediction_stream["rows"]:
            raise ValueError("prediction stream row count differs from detector stream")
        trace_generator.add_stream_artifact(
            artifacts,
            artifact_id=prediction_id,
            kind="packed-reference-observable-prediction-stream",
            relative_path=prediction_path,
            stream=prediction_stream,
        )
        reference_shards.append(
            {
                "shard_id": shard_id,
                "shots": trace_shard["shots"],
                "trace_event_row_offset": trace_shard["event_row_offset"],
                "detector_artifact_id": trace_shard["detector_artifact_id"],
                "prediction_artifact_id": prediction_id,
            }
        )

    _, trace_manifest_sha256 = artifact_stream.hash_file(trace_path)
    reference: dict[str, Any] = {
        "$schema": STREAM_REFERENCE_SCHEMA_ID,
        "schema": REFERENCE_SCHEMA_NAME,
        "format": STREAM_REFERENCE_FORMAT,
        "reference_id": "pending",
        "trace": {
            "trace_id": trace["trace_id"],
            "manifest_sha256": trace_manifest_sha256,
            "circuit_sha256": trace_descriptors["stim-circuit"]["sha256"],
            "source_detector_error_model_sha256": trace_descriptors[
                "detector-error-model"
            ]["sha256"],
        },
        "decoder": {
            "name": "pymatching",
            "version": pymatching.__version__,
            "algorithm": REFERENCE_ALGORITHM,
            "enable_correlations": REFERENCE_CORRELATIONS,
            "source_sha256": PYMATCHING_SOURCE_SHA256,
            "embedded_stim_revision": PYMATCHING_STIM_REVISION,
            "matching_dem_options": matching_dem_options(trace),
            "batch_shots": trace_generator.STREAM_BATCH_SHOTS,
        },
        "dimensions": {
            "detectors": dimensions["detectors"],
            "observables": dimensions["observables"],
            "observable_bytes_per_shot": dimensions["observable_bytes_per_shot"],
            "encoding": OBSERVABLE_ENCODING,
        },
        "prediction_identity": STREAM_PREDICTION_IDENTITY,
        "sampling": {
            "total_shots": trace["sampling"]["total_shots"],
            "shards": reference_shards,
        },
        "artifacts": artifacts,
    }
    reference["reference_id"] = identity(reference, "reference_id")
    write_json(output / "manifest.json", reference)
    validate_reference_format2(
        trace_path,
        trace_schema_path,
        output / "manifest.json",
        reference_schema_path,
    )


def validate_reference_format2(
    trace_path: pathlib.Path,
    trace_schema_path: pathlib.Path,
    reference_path: pathlib.Path,
    reference_schema_path: pathlib.Path,
) -> dict[str, Any]:
    trace_generator.validate_manifest(
        trace_path, trace_schema_path, trace_generator.stim.__version__
    )
    trace = read_json(trace_path, "trace manifest")
    reference = read_json(reference_path, "reference prediction manifest")
    validate_schema(reference, reference_schema_path, "reference prediction manifest")
    if (
        trace["format"] != trace_generator.STREAM_MANIFEST_FORMAT
        or reference["$schema"] != STREAM_REFERENCE_SCHEMA_ID
        or reference["schema"] != REFERENCE_SCHEMA_NAME
        or reference["format"] != STREAM_REFERENCE_FORMAT
        or reference["reference_id"] != identity(reference, "reference_id")
    ):
        raise ValueError("streamed reference prediction identity is invalid")
    _, trace_manifest_sha256 = artifact_stream.hash_file(trace_path)
    trace_artifacts = trace_generator.format2_artifact_paths(trace_path, trace)
    trace_descriptors = {
        artifact_id: descriptor
        for artifact_id, (descriptor, _) in trace_artifacts.items()
    }
    if reference["trace"] != {
        "trace_id": trace["trace_id"],
        "manifest_sha256": trace_manifest_sha256,
        "circuit_sha256": trace_descriptors["stim-circuit"]["sha256"],
        "source_detector_error_model_sha256": trace_descriptors["detector-error-model"][
            "sha256"
        ],
    }:
        raise ValueError("streamed reference binds a different trace")
    expected_decoder = {
        "name": "pymatching",
        "version": pymatching.__version__,
        "algorithm": REFERENCE_ALGORITHM,
        "enable_correlations": REFERENCE_CORRELATIONS,
        "source_sha256": PYMATCHING_SOURCE_SHA256,
        "embedded_stim_revision": PYMATCHING_STIM_REVISION,
        "matching_dem_options": matching_dem_options(trace),
        "batch_shots": trace_generator.STREAM_BATCH_SHOTS,
    }
    if reference["decoder"] != expected_decoder:
        raise ValueError("reference decoder contract differs from pinned PyMatching")
    dimensions = trace["dimensions"]
    if reference["dimensions"] != {
        "detectors": dimensions["detectors"],
        "observables": dimensions["observables"],
        "observable_bytes_per_shot": dimensions["observable_bytes_per_shot"],
        "encoding": OBSERVABLE_ENCODING,
    }:
        raise ValueError("reference prediction dimensions differ from the trace")
    if reference["prediction_identity"] != STREAM_PREDICTION_IDENTITY:
        raise ValueError("reference prediction identity/offset rule is noncanonical")

    reference_artifacts = trace_generator.format2_artifact_paths(
        reference_path, reference
    )
    dem_descriptor, _ = reference_artifacts.get(
        "pymatching-detector-error-model", ({}, pathlib.Path())
    )
    dem, matching = _build_stream_matching(trace_path, trace)
    if (
        dem_descriptor.get("kind") != "pymatching-detector-error-model"
        or "rows" in dem_descriptor
        or trace_generator.read_bounded_artifact(reference_path.parent, dem_descriptor)
        != trace_generator.stim_text(dem)
    ):
        raise ValueError("reference matching DEM differs from the frozen circuit")

    trace_shards = trace["sampling"]["shards"]
    reference_shards = reference["sampling"]["shards"]
    if len(reference_shards) != len(trace_shards):
        raise ValueError("reference shard count differs from the trace")
    expected_artifact_ids = {"pymatching-detector-error-model"}
    total_shots = 0
    for trace_shard, reference_shard in zip(
        trace_shards, reference_shards, strict=True
    ):
        prediction_id = f"predictions-{trace_shard['shard_id']}"
        if reference_shard != {
            "shard_id": trace_shard["shard_id"],
            "shots": trace_shard["shots"],
            "trace_event_row_offset": trace_shard["event_row_offset"],
            "detector_artifact_id": trace_shard["detector_artifact_id"],
            "prediction_artifact_id": prediction_id,
        }:
            raise ValueError("reference shard association is invalid")
        expected_artifact_ids.add(prediction_id)
        prediction_descriptor, prediction_path = reference_artifacts.get(
            prediction_id, ({}, pathlib.Path())
        )
        if (
            prediction_descriptor.get("kind")
            != "packed-reference-observable-prediction-stream"
            or prediction_descriptor.get("rows") != trace_shard["shots"]
            or prediction_descriptor.get("row_bytes")
            != dimensions["observable_bytes_per_shot"]
            or prediction_descriptor.get("chunk_rows")
            != trace_generator.STREAM_BATCH_SHOTS
        ):
            raise ValueError("reference prediction stream descriptor is inconsistent")
        artifact_stream.validate_fixed_stream(prediction_path, prediction_descriptor)
        _, detector_path = trace_artifacts[trace_shard["detector_artifact_id"]]
        with prediction_path.open("rb") as prediction_source:
            for _, detector_data in artifact_stream.iter_fixed_batches(
                detector_path,
                row_bytes=dimensions["detector_bytes_per_shot"],
                rows=trace_shard["shots"],
                batch_rows=trace_generator.STREAM_BATCH_SHOTS,
            ):
                shots = len(detector_data) // dimensions["detector_bytes_per_shot"]
                expected = decode_packed_detectors(
                    matching,
                    detector_data,
                    shots,
                    dimensions["detectors"],
                    dimensions["detector_bytes_per_shot"],
                    dimensions["observables"],
                    chunk_shots=trace_generator.STREAM_BATCH_SHOTS,
                )
                actual = prediction_source.read(len(expected))
                if actual != expected:
                    raise ValueError(
                        "reference predictions differ from fixed-batch PyMatching"
                    )
            if prediction_source.read(1):
                raise ValueError("prediction stream has undeclared trailing bytes")
        total_shots += trace_shard["shots"]
    if (
        total_shots != trace["sampling"]["total_shots"]
        or reference["sampling"]["total_shots"] != total_shots
        or set(reference_artifacts) != expected_artifact_ids
    ):
        raise ValueError("reference sampling coverage differs from the trace")
    return reference


def iter_format2_prediction_references(
    trace_path: pathlib.Path,
    trace: dict[str, Any],
    reference: dict[str, Any],
) -> Iterable[dict[str, Any]]:
    """Yield stable prediction references without indexing per-shot rows."""

    by_detector_artifact = {
        shard["detector_artifact_id"]: shard
        for shard in reference["sampling"]["shards"]
    }
    observable_bytes = reference["dimensions"]["observable_bytes_per_shot"]
    for event in trace_generator.iter_format2_events(trace_path, trace):
        shard = by_detector_artifact[event["detectors"]["artifact_id"]]
        shot_index = event["detectors"]["shot_index"]
        yield expected_event_identity(event) | {
            "prediction": {
                "artifact_id": shard["prediction_artifact_id"],
                "shot_index": shot_index,
                "byte_offset": shot_index * observable_bytes,
                "byte_count": observable_bytes,
                "bit_count": reference["dimensions"]["observables"],
            }
        }


def generate_reference(
    trace_path: pathlib.Path,
    trace_schema_path: pathlib.Path,
    reference_schema_path: pathlib.Path,
    output: pathlib.Path,
) -> None:
    trace = read_json(trace_path, "trace manifest")
    if trace.get("format") == FORMAT:
        generate_reference_format1(
            trace_path, trace_schema_path, reference_schema_path, output
        )
    elif trace.get("format") == trace_generator.STREAM_MANIFEST_FORMAT:
        generate_reference_format2(
            trace_path, trace_schema_path, reference_schema_path, output
        )
    else:
        raise ValueError("unsupported trace format for reference generation")


def validate_reference(
    trace_path: pathlib.Path,
    trace_schema_path: pathlib.Path,
    reference_path: pathlib.Path,
    reference_schema_path: pathlib.Path,
) -> dict[str, Any]:
    trace = read_json(trace_path, "trace manifest")
    reference = read_json(reference_path, "reference prediction manifest")
    if trace.get("format") != reference.get("format"):
        raise ValueError("trace and reference formats differ")
    if trace.get("format") == FORMAT:
        return validate_reference_format1(
            trace_path, trace_schema_path, reference_path, reference_schema_path
        )
    if trace.get("format") == trace_generator.STREAM_MANIFEST_FORMAT:
        return validate_reference_format2(
            trace_path, trace_schema_path, reference_path, reference_schema_path
        )
    raise ValueError("unsupported reference prediction format")


def mapping_artifact_descriptors(mapping: dict[str, Any]) -> list[dict[str, Any]]:
    return [
        mapping["interfaces"]["detector_input"]["artifact"],
        mapping["interfaces"]["correction_output"]["artifact"],
    ]


def validate_mapping(
    trace: dict[str, Any],
    mapping_path: pathlib.Path,
    mapping_schema_path: pathlib.Path,
) -> dict[str, Any]:
    mapping = read_json(mapping_path, "decoder mapping manifest")
    validate_schema(mapping, mapping_schema_path, "decoder mapping manifest")
    if (
        mapping["$schema"] != MAPPING_SCHEMA_ID
        or mapping["schema"] != MAPPING_SCHEMA_NAME
        or mapping["format"] != FORMAT
        or mapping["mapping_id"] != identity(mapping, "mapping_id")
    ):
        raise ValueError("decoder mapping identity is invalid")
    if mapping["trace_contract"] != trace_binding(trace):
        raise ValueError("decoder mapping binds a different Stim contract")
    if (
        mapping["interfaces"]["detector_input"]["interface"]
        != DETECTOR_MAPPING_INTERFACE
        or mapping["interfaces"]["correction_output"]["interface"]
        != CORRECTION_MAPPING_INTERFACE
    ):
        raise ValueError("decoder mapping uses an unsupported interface")
    validation = mapping["validation"]
    if (
        not validation["detector_mapping_complete"]
        or not validation["observable_mapping_complete"]
        or validation["elementary_faults_checked"] < 1
    ):
        raise ValueError("decoder mapping does not carry completeness evidence")
    artifacts = mapping_artifact_descriptors(mapping)
    if artifacts[0]["artifact_id"] == artifacts[1]["artifact_id"]:
        raise ValueError("decoder mapping artifacts must have distinct identities")
    artifact_data(mapping_path.parent, artifacts, "mapping")
    return mapping


def validate_hex_observables(value: Any, observable_bits: int, subject: str) -> bytes:
    if not isinstance(value, str) or HEX_PATTERN.fullmatch(value) is None:
        raise ValueError(f"{subject} must be lowercase hexadecimal")
    try:
        data = bytes.fromhex(value)
    except ValueError as error:
        raise ValueError(f"{subject} must contain complete bytes") from error
    if data.hex() != value:
        raise ValueError(f"{subject} must use canonical lowercase byte encoding")
    check_packed_bits(data, observable_bits, subject)
    return data


def validate_outcomes(
    trace: dict[str, Any],
    mapping: dict[str, Any],
    mapping_path: pathlib.Path,
    outcomes_path: pathlib.Path,
    outcomes_schema_path: pathlib.Path,
) -> dict[str, Any]:
    outcomes = read_json(outcomes_path, "decoder outcomes manifest")
    validate_schema(outcomes, outcomes_schema_path, "decoder outcomes manifest")
    if (
        outcomes["$schema"] != OUTCOMES_SCHEMA_ID
        or outcomes["schema"] != OUTCOMES_SCHEMA_NAME
        or outcomes["format"] != FORMAT
        or outcomes["outcomes_id"] != identity(outcomes, "outcomes_id")
    ):
        raise ValueError("decoder outcomes identity is invalid")
    if outcomes["trace_id"] != trace["trace_id"]:
        raise ValueError("decoder outcomes bind a different trace")
    expected_mapping = {
        "mapping_id": mapping["mapping_id"],
        "manifest_sha256": sha256_bytes(mapping_path.read_bytes()),
    }
    if outcomes["mapping"] != expected_mapping:
        raise ValueError("decoder outcomes bind a different mapping artifact")
    if outcomes["decoder"] != mapping["producer"]:
        raise ValueError("decoder outcome producer differs from the mapping producer")
    dimensions = outcomes["observables"]
    if dimensions != {
        "count": trace["dimensions"]["observables"],
        "encoding": OBSERVABLE_ENCODING,
    }:
        raise ValueError("decoder outcome dimensions differ from the trace")
    outcomes_by_event = join_events(
        trace["events"], outcomes["outcomes"], "decoder outcomes"
    )
    for trace_event in trace["events"]:
        outcome = outcomes_by_event[
            event_identity_key(trace_event, "trace outcome event")
        ]
        if outcome["status"] == "decoded":
            if outcome["predicted_observables"] is None:
                raise ValueError("decoded outcome has no observable prediction")
            validate_hex_observables(
                outcome["predicted_observables"],
                trace["dimensions"]["observables"],
                f"decoder outcome {outcome['event_id']}",
            )
            if outcome["reason"] is not None:
                raise ValueError("decoded outcome must not carry a rejection reason")
        elif (
            outcome["predicted_observables"] is not None
            or not isinstance(outcome["reason"], str)
            or not outcome["reason"]
        ):
            raise ValueError("rejected or dropped outcome fields are inconsistent")
    return outcomes


def validate_timings(
    trace: dict[str, Any],
    timings_path: pathlib.Path,
    timings_schema_path: pathlib.Path,
) -> dict[str, Any]:
    timings = read_json(timings_path, "complete-correction timing manifest")
    validate_schema(timings, timings_schema_path, "complete-correction timing manifest")
    if (
        timings["$schema"] != TIMINGS_SCHEMA_ID
        or timings["schema"] != TIMINGS_SCHEMA_NAME
        or timings["format"] != FORMAT
        or timings["timings_id"] != identity(timings, "timings_id")
        or timings["trace_id"] != trace["trace_id"]
        or timings["boundary"] != TIMING_BOUNDARY
    ):
        raise ValueError("complete-correction timing identity is invalid")
    timings_by_event = join_events(
        trace["events"], timings["events"], "complete-correction timings"
    )
    for trace_event in trace["events"]:
        timing = timings_by_event[event_identity_key(trace_event, "trace timing event")]
        if (
            timing["arrival_ns"] != trace_event["arrival_ns"]
            or timing["deadline_ns"] != trace_event["deadline_ns"]
        ):
            raise ValueError("timing event boundaries differ from the trace")
        if timing["status"] == "completed":
            completion = timing["complete_correction_ns"]
            latency = timing["complete_correction_latency_ns"]
            if (
                completion is None
                or latency is None
                or completion < timing["arrival_ns"]
                or completion - timing["arrival_ns"] != latency
                or timing["reason"] is not None
            ):
                raise ValueError("completed timing fields are inconsistent")
        elif (
            timing["complete_correction_ns"] is not None
            or timing["complete_correction_latency_ns"] is not None
            or not isinstance(timing["reason"], str)
            or not timing["reason"]
        ):
            raise ValueError("rejected or dropped timing fields are inconsistent")
    return timings


def timings_from_evaluator(
    trace_path: pathlib.Path,
    trace_schema_path: pathlib.Path,
    evaluator_result_path: pathlib.Path,
    timings_schema_path: pathlib.Path,
    output_path: pathlib.Path,
) -> None:
    trace, _ = load_trace(trace_path, trace_schema_path)
    evaluator = read_json(evaluator_result_path, "evaluator result")
    required = {"format", "trace_id", "events"}
    if not required.issubset(evaluator) or evaluator["format"] != 1:
        raise ValueError("evaluator result format is unsupported")
    if evaluator["trace_id"] != trace["trace_id"]:
        raise ValueError("evaluator result binds a different trace")
    evaluator_events = evaluator.get("events")
    if not isinstance(evaluator_events, list):
        raise ValueError("evaluator result events must be an array")
    evaluator_by_event = join_events(
        trace["events"], evaluator_events, "evaluator result"
    )

    events: list[dict[str, Any]] = []
    for trace_event in trace["events"]:
        expected = expected_event_identity(trace_event)
        evaluator_event = evaluator_by_event[
            event_identity_key(trace_event, "trace evaluator event")
        ]
        status = evaluator_event.get("status")
        if status not in {"completed", "rejected", "dropped"}:
            raise ValueError("evaluator event has an unsupported terminal status")
        if (
            evaluator_event.get("arrival_ns") != trace_event["arrival_ns"]
            or evaluator_event.get("deadline_ns") != trace_event["deadline_ns"]
        ):
            raise ValueError("evaluator event timing boundaries differ from the trace")
        completion = evaluator_event.get("completion_ns")
        latency = evaluator_event.get("latency_ns")
        if status == "completed":
            if (
                not isinstance(completion, int)
                or isinstance(completion, bool)
                or not isinstance(latency, int)
                or isinstance(latency, bool)
                or completion - trace_event["arrival_ns"] != latency
            ):
                raise ValueError("evaluator completion fields are inconsistent")
            reason = None
        else:
            if completion is not None or latency is not None:
                raise ValueError(
                    "non-completed evaluator event carries completion timing"
                )
            raw_reason = evaluator_event.get("rejection_reason")
            reason = (
                raw_reason if isinstance(raw_reason, str) and raw_reason else status
            )
        events.append(
            expected
            | {
                "arrival_ns": trace_event["arrival_ns"],
                "deadline_ns": trace_event["deadline_ns"],
                "status": status,
                "complete_correction_ns": completion,
                "complete_correction_latency_ns": latency,
                "reason": reason,
            }
        )

    timings: dict[str, Any] = {
        "$schema": TIMINGS_SCHEMA_ID,
        "schema": TIMINGS_SCHEMA_NAME,
        "format": FORMAT,
        "timings_id": "pending",
        "trace_id": trace["trace_id"],
        "producer": {
            "name": "qshell-evaluator",
            "source": evaluator_result_path.name,
            "source_sha256": sha256_bytes(evaluator_result_path.read_bytes()),
        },
        "boundary": TIMING_BOUNDARY,
        "events": events,
    }
    timings["timings_id"] = identity(timings, "timings_id")
    write_json(output_path, timings)
    validate_timings(trace, output_path, timings_schema_path)


def trace_observable_bytes(
    trace: dict[str, Any], trace_artifacts: dict[str, bytes], event: dict[str, Any]
) -> bytes:
    sample = event["observables"]
    start = sample["byte_offset"]
    stop = start + sample["byte_count"]
    data = trace_artifacts[sample["artifact_id"]][start:stop]
    if len(data) != sample["byte_count"] or sha256_bytes(data) != sample["sha256"]:
        raise ValueError("trace observable sample checksum differs")
    check_packed_bits(data, sample["bit_count"], "trace observable sample")
    return data


def reference_observable_bytes(
    reference: dict[str, Any],
    reference_artifacts: dict[str, bytes],
    prediction: dict[str, Any],
) -> bytes:
    return checked_sample_slice(
        reference,
        reference_artifacts,
        prediction["prediction"],
        "packed-reference-observable-predictions",
    )


def clopper_pearson(failures: int, trials: int) -> dict[str, Any]:
    if failures < 0 or trials < 0 or failures > trials:
        raise ValueError("binomial counts are invalid")
    if trials == 0:
        return {
            "method": "clopper-pearson-exact",
            "confidence": 0.95,
            "lower": None,
            "upper": None,
        }
    alpha = 0.05
    lower = (
        0.0
        if failures == 0
        else float(scipy.stats.beta.ppf(alpha / 2, failures, trials - failures + 1))
    )
    upper = (
        1.0
        if failures == trials
        else float(scipy.stats.beta.ppf(1 - alpha / 2, failures + 1, trials - failures))
    )
    if not (math.isfinite(lower) and math.isfinite(upper)):
        raise ValueError("exact binomial interval is not finite")
    return {
        "method": "clopper-pearson-exact",
        "confidence": 0.95,
        "lower": lower,
        "upper": upper,
    }


def binomial_metric(failures: int, trials: int) -> dict[str, Any]:
    return {
        "failures": failures,
        "trials": trials,
        "rate": None if trials == 0 else failures / trials,
        "interval": clopper_pearson(failures, trials),
    }


def failure_combinations(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    causes = ("logical_error", "late", "rejected", "dropped")
    counts: dict[tuple[bool, ...], int] = {
        combination: 0 for combination in itertools.product((False, True), repeat=4)
    }
    for row in rows:
        combination = tuple(bool(row[cause]) for cause in causes)
        counts[combination] += 1
    return [
        {
            "logical_error": combination[0],
            "late": combination[1],
            "rejected": combination[2],
            "dropped": combination[3],
            "count": counts[combination],
        }
        for combination in itertools.product((False, True), repeat=4)
    ]


def intersection_counts(rows: list[dict[str, Any]]) -> dict[str, int]:
    causes = ("logical_error", "late", "rejected", "dropped")
    result: dict[str, int] = {}
    for size in range(2, len(causes) + 1):
        for selected in itertools.combinations(causes, size):
            result["_and_".join(selected)] = sum(
                all(bool(row[cause]) for cause in selected) for row in rows
            )
    return result


def assess(
    trace_path: pathlib.Path,
    trace_schema_path: pathlib.Path,
    reference_path: pathlib.Path,
    reference_schema_path: pathlib.Path,
    mapping_path: pathlib.Path,
    mapping_schema_path: pathlib.Path,
    outcomes_path: pathlib.Path,
    outcomes_schema_path: pathlib.Path,
    timings_path: pathlib.Path,
    timings_schema_path: pathlib.Path,
    metrics_schema_path: pathlib.Path,
    output_path: pathlib.Path,
) -> None:
    trace, trace_artifacts = load_trace(trace_path, trace_schema_path)
    reference = validate_reference(
        trace_path, trace_schema_path, reference_path, reference_schema_path
    )
    mapping = validate_mapping(trace, mapping_path, mapping_schema_path)
    outcomes = validate_outcomes(
        trace, mapping, mapping_path, outcomes_path, outcomes_schema_path
    )
    timings = validate_timings(trace, timings_path, timings_schema_path)
    reference_artifacts = artifact_data(
        reference_path.parent, reference["artifacts"], "reference"
    )

    predictions_by_event = join_events(
        trace["events"], reference["predictions"], "reference predictions"
    )
    outcomes_by_event = join_events(
        trace["events"], outcomes["outcomes"], "decoder outcomes"
    )
    timings_by_event = join_events(
        trace["events"], timings["events"], "complete-correction timings"
    )

    rows: list[dict[str, Any]] = []
    reference_failures = 0
    intrinsic_failures = 0
    intrinsic_trials = 0
    decoded = 0
    outcome_rejected = 0
    outcome_dropped = 0
    for trace_event in trace["events"]:
        key = event_identity_key(trace_event, "trace assessment event")
        prediction = predictions_by_event[key]
        outcome = outcomes_by_event[key]
        timing = timings_by_event[key]
        actual = trace_observable_bytes(trace, trace_artifacts, trace_event)
        reference_prediction = reference_observable_bytes(
            reference, reference_artifacts, prediction
        )
        reference_logical_error = reference_prediction != actual
        reference_failures += reference_logical_error

        decoder_prediction: bytes | None = None
        intrinsic_logical_error: bool | None = None
        if outcome["status"] == "decoded":
            decoded += 1
            intrinsic_trials += 1
            decoder_prediction = validate_hex_observables(
                outcome["predicted_observables"],
                trace["dimensions"]["observables"],
                f"decoder outcome {outcome['event_id']}",
            )
            intrinsic_logical_error = decoder_prediction != actual
            intrinsic_failures += intrinsic_logical_error
        elif outcome["status"] == "rejected":
            outcome_rejected += 1
        else:
            outcome_dropped += 1

        late = (
            timing["status"] == "completed"
            and timing["complete_correction_ns"] >= trace_event["deadline_ns"]
        )
        rejected = outcome["status"] == "rejected" or timing["status"] == "rejected"
        dropped = outcome["status"] == "dropped" or timing["status"] == "dropped"
        logical_error = intrinsic_logical_error is True
        operational_failure = logical_error or late or rejected or dropped
        rows.append(
            expected_event_identity(trace_event)
            | {
                "arrival_ns": trace_event["arrival_ns"],
                "deadline_ns": trace_event["deadline_ns"],
                "complete_correction_ns": timing["complete_correction_ns"],
                "complete_correction_latency_ns": timing[
                    "complete_correction_latency_ns"
                ],
                "decoder_status": outcome["status"],
                "timing_status": timing["status"],
                "actual_observables": actual.hex(),
                "reference_predicted_observables": reference_prediction.hex(),
                "decoder_predicted_observables": (
                    None if decoder_prediction is None else decoder_prediction.hex()
                ),
                "reference_logical_error": reference_logical_error,
                "intrinsic_logical_error": intrinsic_logical_error,
                "logical_error": logical_error,
                "late": late,
                "rejected": rejected,
                "dropped": dropped,
                "operational_failure": operational_failure,
            }
        )

    total = len(rows)
    late_count = sum(row["late"] for row in rows)
    rejected_count = sum(row["rejected"] for row in rows)
    dropped_count = sum(row["dropped"] for row in rows)
    operational_count = sum(row["operational_failure"] for row in rows)
    metrics: dict[str, Any] = {
        "$schema": METRICS_SCHEMA_ID,
        "schema": METRICS_SCHEMA_NAME,
        "format": FORMAT,
        "evaluation_id": "pending",
        "inputs": {
            "trace_id": trace["trace_id"],
            "reference_id": reference["reference_id"],
            "mapping_id": mapping["mapping_id"],
            "outcomes_id": outcomes["outcomes_id"],
            "timings_id": timings["timings_id"],
            "trace_manifest_sha256": sha256_bytes(trace_path.read_bytes()),
            "reference_manifest_sha256": sha256_bytes(reference_path.read_bytes()),
            "mapping_manifest_sha256": sha256_bytes(mapping_path.read_bytes()),
            "outcomes_manifest_sha256": sha256_bytes(outcomes_path.read_bytes()),
            "timings_manifest_sha256": sha256_bytes(timings_path.read_bytes()),
        },
        "deadline": TIMING_BOUNDARY,
        "counts": {
            "offered": total,
            "decoder_outcomes": {
                "decoded": decoded,
                "rejected": outcome_rejected,
                "dropped": outcome_dropped,
            },
            "intrinsic_evaluated": intrinsic_trials,
        },
        "metrics": {
            "reference_logical_error": binomial_metric(reference_failures, total),
            "intrinsic_logical_error": binomial_metric(
                intrinsic_failures, intrinsic_trials
            ),
            "late": binomial_metric(late_count, total),
            "rejected": binomial_metric(rejected_count, total),
            "dropped": binomial_metric(dropped_count, total),
            "operational_failure": binomial_metric(operational_count, total),
        },
        "failure_accounting": {
            "set_union": ["logical_error", "late", "rejected", "dropped"],
            "sum_of_individual_counts": (
                intrinsic_failures + late_count + rejected_count + dropped_count
            ),
            "union_count": operational_count,
            "intersections": intersection_counts(rows),
            "exclusive_combinations": failure_combinations(rows),
        },
        "events": rows,
    }
    metrics["evaluation_id"] = identity(metrics, "evaluation_id")
    validate_schema(metrics, metrics_schema_path, "logical failure metrics")
    write_json(output_path, metrics)


def add_common_trace_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--trace-manifest", required=True, type=pathlib.Path)
    parser.add_argument("--trace-schema", required=True, type=pathlib.Path)


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="qshell-stim-evaluation", description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    reference = subparsers.add_parser(
        "reference", help="generate pinned PyMatching observable predictions"
    )
    add_common_trace_arguments(reference)
    reference.add_argument("--reference-schema", required=True, type=pathlib.Path)
    reference.add_argument("--output", required=True, type=pathlib.Path)

    validate_reference_parser = subparsers.add_parser(
        "validate-reference", help="validate and replay reference predictions"
    )
    add_common_trace_arguments(validate_reference_parser)
    validate_reference_parser.add_argument(
        "--reference-manifest", required=True, type=pathlib.Path
    )
    validate_reference_parser.add_argument(
        "--reference-schema", required=True, type=pathlib.Path
    )

    validate_mapping_parser = subparsers.add_parser(
        "validate-mapping", help="validate a decoder-owner mapping artifact"
    )
    add_common_trace_arguments(validate_mapping_parser)
    validate_mapping_parser.add_argument(
        "--mapping-manifest", required=True, type=pathlib.Path
    )
    validate_mapping_parser.add_argument(
        "--mapping-schema", required=True, type=pathlib.Path
    )

    timings = subparsers.add_parser(
        "timings", help="normalize evaluator output at the complete-correction boundary"
    )
    add_common_trace_arguments(timings)
    timings.add_argument("--evaluator-result", required=True, type=pathlib.Path)
    timings.add_argument("--timings-schema", required=True, type=pathlib.Path)
    timings.add_argument("--output", required=True, type=pathlib.Path)

    assessment = subparsers.add_parser(
        "assess",
        help="join decoder outcomes and correction timings and report failures",
    )
    add_common_trace_arguments(assessment)
    for argument in (
        "reference-manifest",
        "reference-schema",
        "mapping-manifest",
        "mapping-schema",
        "outcomes-manifest",
        "outcomes-schema",
        "timings-manifest",
        "timings-schema",
        "metrics-schema",
    ):
        assessment.add_argument(f"--{argument}", required=True, type=pathlib.Path)
    assessment.add_argument("--output", required=True, type=pathlib.Path)
    return parser.parse_args(list(argv))


def main(argv: Iterable[str] = sys.argv[1:]) -> int:
    args = parse_args(argv)
    try:
        if args.command == "reference":
            generate_reference(
                args.trace_manifest,
                args.trace_schema,
                args.reference_schema,
                args.output,
            )
        elif args.command == "validate-reference":
            validate_reference(
                args.trace_manifest,
                args.trace_schema,
                args.reference_manifest,
                args.reference_schema,
            )
        elif args.command == "validate-mapping":
            trace, _ = load_trace(args.trace_manifest, args.trace_schema)
            validate_mapping(trace, args.mapping_manifest, args.mapping_schema)
        elif args.command == "timings":
            timings_from_evaluator(
                args.trace_manifest,
                args.trace_schema,
                args.evaluator_result,
                args.timings_schema,
                args.output,
            )
        else:
            assess(
                args.trace_manifest,
                args.trace_schema,
                args.reference_manifest,
                args.reference_schema,
                args.mapping_manifest,
                args.mapping_schema,
                args.outcomes_manifest,
                args.outcomes_schema,
                args.timings_manifest,
                args.timings_schema,
                args.metrics_schema,
                args.output,
            )
    except (
        KeyError,
        OSError,
        TypeError,
        ValueError,
        jsonschema.SchemaError,
        jsonschema.ValidationError,
    ) as error:
        print(f"qshell-stim-evaluation: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
