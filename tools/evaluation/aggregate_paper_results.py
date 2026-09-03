#!/usr/bin/env python3
"""Build deterministic paper-result bundles from versioned QShell evidence."""

from __future__ import annotations

import argparse
import csv
import hashlib
import itertools
import json
import os
import pathlib
import re
import shutil
import sqlite3
import struct
import sys
import tempfile
from collections import Counter, OrderedDict
from collections.abc import Iterable, Iterator, Sequence
from dataclasses import dataclass, field
from typing import Any, BinaryIO

import jsonschema

import artifact_stream
import stream_rows
from publication_statistics import exact_rate, wilson_score_interval

FORMAT = 1
STREAM_FORMAT = 2
SUPPORTED_FORMATS = (FORMAT, STREAM_FORMAT)
DEFAULT_CHUNK_ROWS = 4096
MAX_CHUNK_ROWS = 65536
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
EVENT_IDENTITY_FIELDS = (
    "event_id",
    "sample_id",
    "patch_id",
    "context_id",
    "round_id",
)
FAILURE_CAUSES = ("logical_error", "late", "rejected", "dropped")
PACKED_ENCODING = "packed-little-endian-bits"
HEX_RE = re.compile(r"^(?:[0-9a-f]{2})+$")
SUM_LINE_RE = re.compile(r"^([0-9a-f]{64})  ([A-Za-z0-9._/-]+)$")
PUBLICATION_STATISTICS_SOURCE = pathlib.Path(__file__).with_name(
    "publication_statistics.py"
)


@dataclass(frozen=True)
class Contract:
    filename: str
    schema_id: str
    schema_name: str
    identity_field: str


CONTRACTS = {
    "trace": Contract(
        "evaluation-trace-manifest.schema.json",
        "https://tum-dse.github.io/qshell/schemas/evaluation-trace-manifest-1.json",
        "qshell-stim-trace-manifest",
        "trace_id",
    ),
    "reference": Contract(
        "evaluation-reference-predictions.schema.json",
        "https://tum-dse.github.io/qshell/schemas/evaluation-reference-predictions-1.json",
        "qshell-reference-observable-predictions",
        "reference_id",
    ),
    "outcomes": Contract(
        "evaluation-decoder-outcomes.schema.json",
        "https://tum-dse.github.io/qshell/schemas/evaluation-decoder-outcomes-1.json",
        "qshell-decoder-observable-outcomes",
        "outcomes_id",
    ),
    "timings": Contract(
        "evaluation-correction-timings.schema.json",
        "https://tum-dse.github.io/qshell/schemas/evaluation-correction-timings-1.json",
        "qshell-complete-correction-timings",
        "timings_id",
    ),
}

STREAM_CONTRACTS = {
    "trace": Contract(
        "evaluation-trace-manifest-2.schema.json",
        "https://tum-dse.github.io/qshell/schemas/evaluation-trace-manifest-2.json",
        "qshell-stim-trace-manifest",
        "trace_id",
    ),
    "reference": Contract(
        "evaluation-reference-predictions-2.schema.json",
        "https://tum-dse.github.io/qshell/schemas/evaluation-reference-predictions-2.json",
        "qshell-reference-observable-predictions",
        "reference_id",
    ),
    "outcomes": Contract(
        "evaluation-decoder-outcomes-2.schema.json",
        "https://tum-dse.github.io/qshell/schemas/evaluation-decoder-outcomes-2.json",
        "qshell-decoder-observable-outcomes",
        "outcomes_id",
    ),
    "timings": Contract(
        "evaluation-correction-timings-2.schema.json",
        "https://tum-dse.github.io/qshell/schemas/evaluation-correction-timings-2.json",
        "qshell-complete-correction-timings",
        "timings_id",
    ),
}


class DuplicateKeyError(ValueError):
    """Raised when a JSON object contains duplicate member names."""


def _reject_duplicate_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise DuplicateKeyError(f"duplicate JSON member {key!r}")
        result[key] = value
    return result


def _reject_nonfinite(value: str) -> None:
    raise ValueError(f"non-finite JSON number {value!r} is not allowed")


def read_json(path: pathlib.Path, subject: str) -> dict[str, Any]:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"{subject} must be a regular file: {path}")
    try:
        value = json.loads(
            path.read_text(encoding="utf-8"),
            object_pairs_hook=_reject_duplicate_keys,
            parse_constant=_reject_nonfinite,
        )
    except (OSError, UnicodeError, json.JSONDecodeError, DuplicateKeyError) as error:
        raise ValueError(f"failed to read {subject} {path}: {error}") from error
    if not isinstance(value, dict):
        raise ValueError(f"{subject} must be a JSON object")
    return value


def canonical_bytes(value: Any) -> bytes:
    return json.dumps(
        value,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=True,
        allow_nan=False,
    ).encode("utf-8")


def formatted_json_bytes(value: Any) -> bytes:
    return (
        json.dumps(
            value,
            sort_keys=True,
            indent=2,
            ensure_ascii=True,
            allow_nan=False,
        )
        + "\n"
    ).encode("utf-8")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def content_identity(value: dict[str, Any], identity_field: str) -> str:
    body = {key: item for key, item in value.items() if key != identity_field}
    return "sha256:" + sha256_bytes(canonical_bytes(body))


def write_json(path: pathlib.Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(formatted_json_bytes(value))


def normalized_relative_path(value: str, subject: str) -> pathlib.PurePosixPath:
    if not isinstance(value, str) or not value:
        raise ValueError(f"{subject} must be a nonempty relative path")
    result = pathlib.PurePosixPath(value)
    if (
        result.is_absolute()
        or result.as_posix() != value
        or any(part in {"", ".", ".."} for part in result.parts)
    ):
        raise ValueError(f"{subject} is not a normalized relative path: {value!r}")
    return result


def regular_child(
    root: pathlib.Path, relative: pathlib.PurePosixPath, subject: str
) -> pathlib.Path:
    candidate = root.joinpath(*relative.parts)
    current = root
    for part in relative.parts:
        current = current / part
        if current.is_symlink():
            raise ValueError(f"{subject} traverses a symbolic link: {relative}")
    if not candidate.is_file():
        raise ValueError(f"{subject} is missing: {relative}")
    return candidate


def validate_contract(
    manifest_path: pathlib.Path,
    schema_dir: pathlib.Path,
    contract: Contract,
    subject: str,
    expected_format: int = FORMAT,
) -> tuple[dict[str, Any], pathlib.Path]:
    schema_path = schema_dir / contract.filename
    schema = read_json(schema_path, f"{subject} schema")
    value = read_json(manifest_path, subject)
    try:
        jsonschema.Draft202012Validator.check_schema(schema)
        jsonschema.Draft202012Validator(schema).validate(value)
    except jsonschema.SchemaError as error:
        raise ValueError(f"invalid schema for {subject}: {error.message}") from error
    except jsonschema.ValidationError as error:
        location = ".".join(str(part) for part in error.absolute_path)
        suffix = f" at {location}" if location else ""
        raise ValueError(f"invalid {subject}{suffix}: {error.message}") from error
    if (
        value.get("$schema") != contract.schema_id
        or value.get("schema") != contract.schema_name
        or value.get("format") != expected_format
        or value.get(contract.identity_field)
        != content_identity(value, contract.identity_field)
    ):
        raise ValueError(f"{subject} version or content identity is invalid")
    return value, schema_path


def load_artifacts(
    manifest_path: pathlib.Path,
    descriptors: Sequence[dict[str, Any]],
    subject: str,
) -> dict[str, tuple[dict[str, Any], pathlib.Path, bytes]]:
    artifacts: dict[str, tuple[dict[str, Any], pathlib.Path, bytes]] = {}
    seen_paths: set[str] = set()
    for descriptor in descriptors:
        artifact_id = descriptor["artifact_id"]
        relative_text = descriptor["path"]
        if artifact_id in artifacts or relative_text in seen_paths:
            raise ValueError(f"{subject} artifact identities and paths must be unique")
        seen_paths.add(relative_text)
        relative = normalized_relative_path(relative_text, f"{subject} artifact path")
        path = regular_child(manifest_path.parent, relative, f"{subject} artifact")
        data = path.read_bytes()
        if (
            len(data) != descriptor["bytes"]
            or sha256_bytes(data) != descriptor["sha256"]
        ):
            raise ValueError(f"{subject} artifact checksum differs: {artifact_id}")
        artifacts[artifact_id] = (descriptor, path, data)
    return artifacts


def unique_artifact_by_kind(
    artifacts: dict[str, tuple[dict[str, Any], pathlib.Path, bytes]],
    kind: str,
    subject: str,
) -> tuple[dict[str, Any], pathlib.Path, bytes]:
    matches = [
        artifact for artifact in artifacts.values() if artifact[0].get("kind") == kind
    ]
    if len(matches) != 1:
        raise ValueError(f"{subject} must contain exactly one {kind!r} artifact")
    return matches[0]


def event_key(record: dict[str, Any], subject: str) -> tuple[Any, ...]:
    try:
        return tuple(record[field] for field in EVENT_IDENTITY_FIELDS)
    except KeyError as error:
        raise ValueError(f"{subject} lacks identity field {error.args[0]!r}") from error


def index_records(
    records: Sequence[dict[str, Any]], subject: str
) -> dict[tuple[Any, ...], dict[str, Any]]:
    result: dict[tuple[Any, ...], dict[str, Any]] = {}
    for record in records:
        if not isinstance(record, dict):
            raise ValueError(f"{subject} contains a non-object record")
        key = event_key(record, subject)
        if key in result:
            raise ValueError(f"{subject} contains a duplicate stable event identity")
        result[key] = record
    return result


def join_records(
    trace_events: Sequence[dict[str, Any]],
    records: Sequence[dict[str, Any]],
    subject: str,
) -> dict[tuple[Any, ...], dict[str, Any]]:
    expected = index_records(trace_events, "trace events")
    actual = index_records(records, subject)
    if actual.keys() != expected.keys():
        raise ValueError(f"{subject} stable event identities differ from the trace")
    return actual


def check_packed_bits(data: bytes, bit_count: int, subject: str) -> None:
    expected_bytes = (bit_count + 7) // 8
    if len(data) != expected_bytes:
        raise ValueError(f"{subject} byte count differs from its bit count")
    remainder = bit_count % 8
    if remainder and data and data[-1] >> remainder:
        raise ValueError(f"{subject} has nonzero padding bits")


def sample_bytes(
    reference: dict[str, Any],
    artifacts: dict[str, tuple[dict[str, Any], pathlib.Path, bytes]],
    expected_bits: int,
    expected_kind: str,
    subject: str,
) -> bytes:
    if reference["bit_count"] != expected_bits:
        raise ValueError(f"{subject} bit count differs from the trace dimensions")
    artifact_id = reference["artifact_id"]
    if artifact_id not in artifacts:
        raise ValueError(f"{subject} names an unknown artifact")
    descriptor, _, artifact = artifacts[artifact_id]
    if descriptor.get("kind") != expected_kind:
        raise ValueError(f"{subject} names an artifact of the wrong kind")
    start = reference["byte_offset"]
    stop = start + reference["byte_count"]
    data = artifact[start:stop]
    if (
        len(data) != reference["byte_count"]
        or sha256_bytes(data) != reference["sha256"]
    ):
        raise ValueError(f"{subject} sample checksum differs")
    check_packed_bits(data, expected_bits, subject)
    return data


def canonical_observable_hex(value: Any, bit_count: int, subject: str) -> bytes:
    if not isinstance(value, str) or HEX_RE.fullmatch(value) is None:
        raise ValueError(f"{subject} must use nonempty lowercase hexadecimal bytes")
    data = bytes.fromhex(value)
    if data.hex() != value:
        raise ValueError(f"{subject} is not canonical lowercase hexadecimal")
    check_packed_bits(data, bit_count, subject)
    return data


def validate_versioned_provenance(path: pathlib.Path, subject: str) -> dict[str, Any]:
    value = read_json(path, subject)
    version_markers = [
        value.get("$schema"),
        value.get("schema"),
        value.get("format"),
        value.get("version"),
    ]
    if not any(marker is not None for marker in version_markers):
        raise ValueError(f"{subject} must carry a schema or version marker")
    if "format" in value and (
        not isinstance(value["format"], int)
        or isinstance(value["format"], bool)
        or value["format"] < 1
    ):
        raise ValueError(f"{subject} format must be a positive integer")
    return value


def binomial_metric(failures: int, trials: int) -> dict[str, Any]:
    return {
        "failures": failures,
        "trials": trials,
        "rate": exact_rate(failures, trials),
        "interval": wilson_score_interval(failures, trials),
    }


def validate_publication_intervals(metrics: Any) -> None:
    if not isinstance(metrics, dict) or not metrics:
        raise ValueError("aggregate metrics must be a nonempty object")
    for name, metric in metrics.items():
        if not isinstance(metric, dict):
            raise ValueError(f"aggregate metric {name!r} must be an object")
        try:
            expected = wilson_score_interval(metric["failures"], metric["trials"])
        except KeyError as error:
            raise ValueError(
                f"aggregate metric {name!r} lacks exact binomial counts"
            ) from error
        if metric.get("interval") != expected:
            raise ValueError(
                f"aggregate metric {name!r} does not carry its authoritative "
                "two-sided 95% Wilson score interval"
            )


def failure_intersections(rows: Sequence[dict[str, Any]]) -> dict[str, int]:
    result: dict[str, int] = {}
    for size in range(2, len(FAILURE_CAUSES) + 1):
        for selected in itertools.combinations(FAILURE_CAUSES, size):
            result["_and_".join(selected)] = sum(
                all(bool(row[cause]) for cause in selected) for row in rows
            )
    return result


def exclusive_failure_combinations(
    rows: Sequence[dict[str, Any]],
) -> list[dict[str, Any]]:
    counts = {
        flags: 0
        for flags in itertools.product((False, True), repeat=len(FAILURE_CAUSES))
    }
    for row in rows:
        counts[tuple(bool(row[cause]) for cause in FAILURE_CAUSES)] += 1
    return [
        {cause: flags[index] for index, cause in enumerate(FAILURE_CAUSES)}
        | {"count": counts[flags]}
        for flags in itertools.product((False, True), repeat=len(FAILURE_CAUSES))
    ]


def build_rows(
    trace: dict[str, Any],
    trace_artifacts: dict[str, tuple[dict[str, Any], pathlib.Path, bytes]],
    reference: dict[str, Any],
    reference_artifacts: dict[str, tuple[dict[str, Any], pathlib.Path, bytes]],
    outcomes: dict[str, Any],
    timings: dict[str, Any],
) -> list[dict[str, Any]]:
    observable_bits = trace["dimensions"]["observables"]
    predictions = join_records(
        trace["events"], reference["predictions"], "reference predictions"
    )
    decoder_outcomes = join_records(
        trace["events"], outcomes["outcomes"], "decoder outcomes"
    )
    timing_events = join_records(
        trace["events"], timings["events"], "correction timings"
    )
    rows: list[dict[str, Any]] = []
    for trace_event in trace["events"]:
        key = event_key(trace_event, "trace event")
        prediction = predictions[key]
        outcome = decoder_outcomes[key]
        timing = timing_events[key]
        if trace_event["deadline_ns"] != trace_event["arrival_ns"] + 1000:
            raise ValueError("trace event does not carry the exact 1000 ns deadline")
        if (
            timing["arrival_ns"] != trace_event["arrival_ns"]
            or timing["deadline_ns"] != trace_event["deadline_ns"]
        ):
            raise ValueError("correction timing boundaries differ from the trace")

        actual = sample_bytes(
            trace_event["observables"],
            trace_artifacts,
            observable_bits,
            "packed-observable-samples",
            f"actual observables for {trace_event['event_id']}",
        )
        reference_prediction = sample_bytes(
            prediction["prediction"],
            reference_artifacts,
            observable_bits,
            "packed-reference-observable-predictions",
            f"reference prediction for {trace_event['event_id']}",
        )

        decoder_prediction: bytes | None = None
        intrinsic_error: bool | None = None
        if outcome["status"] == "decoded":
            if (
                outcome["predicted_observables"] is None
                or outcome["reason"] is not None
            ):
                raise ValueError("decoded outcome fields are inconsistent")
            decoder_prediction = canonical_observable_hex(
                outcome["predicted_observables"],
                observable_bits,
                f"decoder prediction for {trace_event['event_id']}",
            )
            intrinsic_error = decoder_prediction != actual
        elif outcome["predicted_observables"] is not None or not outcome["reason"]:
            raise ValueError(
                "rejected or dropped decoder outcome fields are inconsistent"
            )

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
                raise ValueError("completed correction timing fields are inconsistent")
        elif (
            timing["complete_correction_ns"] is not None
            or timing["complete_correction_latency_ns"] is not None
            or not timing["reason"]
        ):
            raise ValueError(
                "rejected or dropped correction timing fields are inconsistent"
            )

        late = (
            timing["status"] == "completed"
            and timing["complete_correction_ns"] >= trace_event["deadline_ns"]
        )
        rejected = outcome["status"] == "rejected" or timing["status"] == "rejected"
        dropped = outcome["status"] == "dropped" or timing["status"] == "dropped"
        logical_error = intrinsic_error is True
        operational_failure = any((logical_error, late, rejected, dropped))
        rows.append(
            {field: trace_event[field] for field in EVENT_IDENTITY_FIELDS}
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
                "decoder_predicted_observables": None
                if decoder_prediction is None
                else decoder_prediction.hex(),
                "reference_logical_error": reference_prediction != actual,
                "intrinsic_logical_error": intrinsic_error,
                "logical_error": logical_error,
                "late": late,
                "rejected": rejected,
                "dropped": dropped,
                "operational_failure": operational_failure,
            }
        )
    return rows


def validate_cross_bindings(
    trace_path: pathlib.Path,
    trace: dict[str, Any],
    trace_artifacts: dict[str, tuple[dict[str, Any], pathlib.Path, bytes]],
    reference: dict[str, Any],
    reference_artifacts: dict[str, tuple[dict[str, Any], pathlib.Path, bytes]],
    outcomes: dict[str, Any],
    timings: dict[str, Any],
) -> None:
    circuit = unique_artifact_by_kind(trace_artifacts, "stim-circuit", "trace")
    dem = unique_artifact_by_kind(trace_artifacts, "stim-detector-error-model", "trace")
    if not any(
        descriptor.get("kind") == "packed-observable-samples"
        for descriptor, _, _ in trace_artifacts.values()
    ):
        raise ValueError("trace has no packed observable sample artifact")
    if not any(
        descriptor.get("kind") == "packed-reference-observable-predictions"
        for descriptor, _, _ in reference_artifacts.values()
    ):
        raise ValueError("reference has no packed prediction artifact")
    expected_trace_binding = {
        "trace_id": trace["trace_id"],
        "manifest_sha256": sha256_file(trace_path),
        "circuit_sha256": circuit[0]["sha256"],
        "source_detector_error_model_sha256": dem[0]["sha256"],
    }
    if reference["trace"] != expected_trace_binding:
        raise ValueError("reference predictions bind a different trace")
    expected_dimensions = {
        "detectors": trace["dimensions"]["detectors"],
        "observables": trace["dimensions"]["observables"],
        "observable_bytes_per_shot": trace["dimensions"]["observable_bytes_per_shot"],
        "encoding": PACKED_ENCODING,
    }
    if reference["dimensions"] != expected_dimensions:
        raise ValueError("reference dimensions differ from the trace")
    if reference["sampling"]["total_shots"] != trace["sampling"]["total_shots"]:
        raise ValueError("reference sampling count differs from the trace")
    if (
        outcomes["trace_id"] != trace["trace_id"]
        or timings["trace_id"] != trace["trace_id"]
    ):
        raise ValueError("decoder evidence binds a different trace")
    if outcomes["observables"] != {
        "count": trace["dimensions"]["observables"],
        "encoding": PACKED_ENCODING,
    }:
        raise ValueError("decoder outcome dimensions differ from the trace")
    boundary = timings["boundary"]
    if boundary != {
        "start": "final-syndrome-available",
        "completion": "complete-correction-usable",
        "deadline_ns": 1000,
        "late_rule": "completion-at-or-after-deadline-is-late",
    }:
        raise ValueError(
            "correction timing boundary is not the frozen deadline contract"
        )
    index_records(trace["events"], "trace events")


def metric_table(rows: Sequence[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    decoded_rows = [row for row in rows if row["intrinsic_logical_error"] is not None]
    definitions = {
        "reference_ler": (
            sum(row["reference_logical_error"] for row in rows),
            len(rows),
        ),
        "intrinsic_ler": (
            sum(row["intrinsic_logical_error"] is True for row in decoded_rows),
            len(decoded_rows),
        ),
        "late_rate": (sum(row["late"] for row in rows), len(rows)),
        "rejection_rate": (sum(row["rejected"] for row in rows), len(rows)),
        "drop_rate": (sum(row["dropped"] for row in rows), len(rows)),
        "operational_failure_rate": (
            sum(row["operational_failure"] for row in rows),
            len(rows),
        ),
    }
    return {
        name: binomial_metric(failures, trials)
        for name, (failures, trials) in definitions.items()
    }


def aggregate_document(
    trace: dict[str, Any],
    reference: dict[str, Any],
    outcomes: dict[str, Any],
    timings: dict[str, Any],
    rows: Sequence[dict[str, Any]],
    input_digests: dict[str, str],
    provenance: dict[str, dict[str, Any]],
) -> dict[str, Any]:
    metrics = metric_table(rows)
    validate_publication_intervals(metrics)
    document: dict[str, Any] = {
        "schema": "qshell-paper-result-aggregate",
        "format": FORMAT,
        "evaluation_id": "pending",
        "inputs": {
            "trace_id": trace["trace_id"],
            "reference_id": reference["reference_id"],
            "mapping_id": outcomes["mapping"]["mapping_id"],
            "mapping_manifest_sha256": outcomes["mapping"]["manifest_sha256"],
            "outcomes_id": outcomes["outcomes_id"],
            "timings_id": timings["timings_id"],
            "sha256": input_digests,
        },
        "provenance": provenance,
        "producers": {
            "reference": reference["decoder"],
            "decoder": outcomes["decoder"],
            "timing": timings["producer"],
        },
        "experiment": trace["experiment"],
        "deadline": timings["boundary"],
        "counts": {
            "offered": len(rows),
            "decoder_status": {
                status: sum(row["decoder_status"] == status for row in rows)
                for status in ("decoded", "rejected", "dropped")
            },
            "timing_status": {
                status: sum(row["timing_status"] == status for row in rows)
                for status in ("completed", "rejected", "dropped")
            },
            "intrinsic_evaluated": metrics["intrinsic_ler"]["trials"],
        },
        "metrics": metrics,
        "failure_accounting": {
            "operation": "set-union",
            "causes": list(FAILURE_CAUSES),
            "union_count": metrics["operational_failure_rate"]["failures"],
            "overlapping_event_count": sum(
                sum(bool(row[cause]) for cause in FAILURE_CAUSES) > 1 for row in rows
            ),
            "intersections": failure_intersections(rows),
            "exclusive_combinations": exclusive_failure_combinations(rows),
        },
    }
    document["evaluation_id"] = content_identity(document, "evaluation_id")
    return document


def raw_document(rows: Sequence[dict[str, Any]], evaluation_id: str) -> dict[str, Any]:
    document: dict[str, Any] = {
        "schema": "qshell-paper-result-events",
        "format": FORMAT,
        "raw_id": "pending",
        "evaluation_id": evaluation_id,
        "events": list(rows),
    }
    document["raw_id"] = content_identity(document, "raw_id")
    return document


def csv_value(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    return str(value)


def write_raw_csv(path: pathlib.Path, rows: Iterable[dict[str, Any]]) -> None:
    fields = list(EVENT_IDENTITY_FIELDS) + [
        "arrival_ns",
        "deadline_ns",
        "complete_correction_ns",
        "complete_correction_latency_ns",
        "decoder_status",
        "timing_status",
        "actual_observables",
        "reference_predicted_observables",
        "decoder_predicted_observables",
        "reference_logical_error",
        "intrinsic_logical_error",
        "logical_error",
        "late",
        "rejected",
        "dropped",
        "operational_failure",
    ]
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields, lineterminator="\n")
        writer.writeheader()
        for row in rows:
            writer.writerow({field: csv_value(row[field]) for field in fields})


def write_aggregate_csv(path: pathlib.Path, metrics: dict[str, dict[str, Any]]) -> None:
    fields = [
        "metric",
        "failures",
        "trials",
        "rate_numerator",
        "rate_denominator",
        "rate_decimal",
        "interval_method",
        "confidence",
        "z",
        "interval_lower",
        "interval_upper",
    ]
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields, lineterminator="\n")
        writer.writeheader()
        for name, metric in metrics.items():
            rate = metric["rate"]
            interval = metric["interval"]
            writer.writerow(
                {
                    "metric": name,
                    "failures": metric["failures"],
                    "trials": metric["trials"],
                    "rate_numerator": rate["numerator"],
                    "rate_denominator": rate["denominator"],
                    "rate_decimal": csv_value(rate["decimal"]),
                    "interval_method": interval["method"],
                    "confidence": interval["confidence"],
                    "z": interval["z"],
                    "interval_lower": csv_value(interval["lower"]),
                    "interval_upper": csv_value(interval["upper"]),
                }
            )


def copy_exact(source: pathlib.Path, destination: pathlib.Path) -> None:
    if source.is_symlink() or not source.is_file():
        raise ValueError(f"input must be a regular file: {source}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with source.open("rb") as reader, destination.open("xb") as writer:
        shutil.copyfileobj(reader, writer)


def file_descriptor(root: pathlib.Path, path: pathlib.Path) -> dict[str, Any]:
    relative = path.relative_to(root).as_posix()
    return {"path": relative, "bytes": path.stat().st_size, "sha256": sha256_file(path)}


def all_regular_files(root: pathlib.Path) -> list[pathlib.Path]:
    result: list[pathlib.Path] = []
    for path in sorted(
        root.rglob("*"), key=lambda item: item.relative_to(root).as_posix()
    ):
        if path.is_symlink():
            raise ValueError(
                f"bundle contains a symbolic link: {path.relative_to(root)}"
            )
        if path.is_file():
            result.append(path)
    return result


def provenance_summary(value: dict[str, Any], digest: str) -> dict[str, Any]:
    return {
        "schema": value.get("$schema", value.get("schema")),
        "format": value.get("format", value.get("version")),
        "sha256": digest,
    }


def prepare_output(path: pathlib.Path) -> None:
    if path.exists():
        if path.is_symlink() or not path.is_dir() or any(path.iterdir()):
            raise ValueError(
                f"output must not exist or must be an empty directory: {path}"
            )
    else:
        path.mkdir(parents=True)


@dataclass(frozen=True)
class StreamArtifact:
    descriptor: dict[str, Any]
    path: pathlib.Path


def load_stream_artifacts(
    manifest_path: pathlib.Path,
    descriptors: Sequence[dict[str, Any]],
    subject: str,
) -> dict[str, StreamArtifact]:
    artifacts: dict[str, StreamArtifact] = {}
    seen_paths: set[str] = set()
    for descriptor in descriptors:
        artifact_id = descriptor["artifact_id"]
        relative_text = descriptor["path"]
        if artifact_id in artifacts or relative_text in seen_paths:
            raise ValueError(f"{subject} artifact identities and paths must be unique")
        seen_paths.add(relative_text)
        relative = normalized_relative_path(relative_text, f"{subject} artifact path")
        path = regular_child(manifest_path.parent, relative, f"{subject} artifact")
        if "rows" in descriptor:
            try:
                artifact_stream.validate_fixed_stream(path, descriptor)
            except ValueError as error:
                raise ValueError(
                    f"{subject} stream artifact {artifact_id!r} is invalid: {error}"
                ) from error
        elif (
            path.stat().st_size != descriptor["bytes"]
            or sha256_file(path) != descriptor["sha256"]
        ):
            raise ValueError(f"{subject} artifact checksum differs: {artifact_id}")
        artifacts[artifact_id] = StreamArtifact(descriptor=descriptor, path=path)
    return artifacts


def require_stream_artifact(
    artifacts: dict[str, StreamArtifact],
    artifact_id: str,
    kind: str,
    subject: str,
) -> StreamArtifact:
    artifact = artifacts.get(artifact_id)
    if artifact is None or artifact.descriptor.get("kind") != kind:
        raise ValueError(f"{subject} is missing canonical artifact {artifact_id!r}")
    return artifact


def iter_stream_trace_events(
    trace_path: pathlib.Path,
    trace: dict[str, Any],
    artifacts: dict[str, StreamArtifact],
) -> Iterator[dict[str, Any]]:
    if trace["event_identity"] != EVENT_IDENTITY:
        raise ValueError("trace event identity contract is not canonical")
    if trace["sample_offsets"] != SAMPLE_OFFSETS:
        raise ValueError("trace sample offset contract is not canonical")
    if trace["event_stream"] != {
        "artifact_id": "events",
        "encoding": EVENT_RECORD_ENCODING,
        "row_bytes": EVENT_RECORD.size,
    }:
        raise ValueError("trace event stream contract is not canonical")

    canonical_static = {
        "generation-config": "generation-config",
        "stim-circuit": "stim-circuit",
        "detector-error-model": "stim-detector-error-model",
        "detector-coordinates": "stim-detector-coordinates",
    }
    expected_artifact_ids = set(canonical_static)
    for artifact_id, kind in canonical_static.items():
        require_stream_artifact(artifacts, artifact_id, kind, "trace")
    event_artifact = require_stream_artifact(
        artifacts, "events", "stim-event-stream", "trace"
    )
    expected_artifact_ids.add("events")

    shards = trace["sampling"]["shards"]
    patches_by_shard: dict[str, dict[str, Any]] = {}
    patch_ids: set[str] = set()
    for patch in trace["patches"]:
        shard_id = patch["shard_id"]
        if shard_id in patches_by_shard or patch["patch_id"] in patch_ids:
            raise ValueError("trace patches contain duplicate identities or shards")
        patches_by_shard[shard_id] = patch
        patch_ids.add(patch["patch_id"])

    shard_ids: set[str] = set()
    expected_row_offset = 0
    dimensions = trace["dimensions"]
    for shard in shards:
        shard_id = shard["shard_id"]
        if shard_id in shard_ids:
            raise ValueError("trace sampling contains a duplicate shard identity")
        shard_ids.add(shard_id)
        if shard_id not in patches_by_shard:
            raise ValueError("trace shard has no unique patch association")
        if (
            shard["event_row_offset"] != expected_row_offset
            or shard["event_byte_offset"] != expected_row_offset * EVENT_RECORD.size
        ):
            raise ValueError("trace shard event offsets are not contiguous")
        for field, kind, row_bytes in (
            (
                "detector_artifact_id",
                "packed-detector-sample-stream",
                dimensions["detector_bytes_per_shot"],
            ),
            (
                "observable_artifact_id",
                "packed-observable-sample-stream",
                dimensions["observable_bytes_per_shot"],
            ),
        ):
            artifact_id = shard[field]
            artifact = require_stream_artifact(artifacts, artifact_id, kind, "trace")
            descriptor = artifact.descriptor
            if (
                descriptor["rows"] != shard["shots"]
                or descriptor["row_bytes"] != row_bytes
                or descriptor["bytes"] != shard["shots"] * row_bytes
            ):
                raise ValueError("trace sample stream dimensions differ from its shard")
            expected_artifact_ids.add(artifact_id)
        expected_row_offset += shard["shots"]

    if set(patches_by_shard) != shard_ids:
        raise ValueError("trace patches and sampling shards differ")
    if (
        expected_row_offset != trace["sampling"]["total_shots"]
        or event_artifact.descriptor["rows"] != expected_row_offset
        or event_artifact.descriptor["row_bytes"] != EVENT_RECORD.size
        or set(artifacts) != expected_artifact_ids
    ):
        raise ValueError("trace stream coverage differs from its declared sampling")

    with event_artifact.path.open("rb") as source:
        for shard in shards:
            patch = patches_by_shard[shard["shard_id"]]
            for batch_start in range(0, shard["shots"], DEFAULT_CHUNK_ROWS):
                batch_rows = min(DEFAULT_CHUNK_ROWS, shard["shots"] - batch_start)
                expected_bytes = batch_rows * EVENT_RECORD.size
                data = source.read(expected_bytes)
                if len(data) != expected_bytes:
                    raise ValueError("trace event stream is truncated")
                for batch_index in range(batch_rows):
                    shot_index = batch_start + batch_index
                    row_offset = shard["event_row_offset"] + shot_index
                    round_id, arrival_ns = EVENT_RECORD.unpack_from(
                        data, batch_index * EVENT_RECORD.size
                    )
                    if arrival_ns > (1 << 64) - 1 - 1000:
                        raise ValueError("trace event deadline exceeds uint64")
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
                        "deadline_ns": arrival_ns + 1000,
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
            raise ValueError("trace event stream has undeclared trailing bytes")


def validate_stream_reference_bindings(
    trace_path: pathlib.Path,
    trace: dict[str, Any],
    trace_artifacts: dict[str, StreamArtifact],
    reference: dict[str, Any],
    reference_artifacts: dict[str, StreamArtifact],
) -> None:
    expected_trace_binding = {
        "trace_id": trace["trace_id"],
        "manifest_sha256": sha256_file(trace_path),
        "circuit_sha256": trace_artifacts["stim-circuit"].descriptor["sha256"],
        "source_detector_error_model_sha256": trace_artifacts[
            "detector-error-model"
        ].descriptor["sha256"],
    }
    if reference["trace"] != expected_trace_binding:
        raise ValueError("reference predictions bind a different trace")
    expected_dimensions = {
        "detectors": trace["dimensions"]["detectors"],
        "observables": trace["dimensions"]["observables"],
        "observable_bytes_per_shot": trace["dimensions"]["observable_bytes_per_shot"],
        "encoding": PACKED_ENCODING,
    }
    if reference["dimensions"] != expected_dimensions:
        raise ValueError("reference dimensions differ from the trace")
    if reference["prediction_identity"] != {
        "scheme": "trace-shard-shot-v1",
        "event_identity": "inherited-from-trace-shard-and-shot",
        "stream_order": "manifest-shard-order-then-shot-index",
        "offset_rule": "byte_offset=shot_index*observable_bytes_per_shot",
    }:
        raise ValueError("reference prediction identity contract is not canonical")

    matching = require_stream_artifact(
        reference_artifacts,
        "pymatching-detector-error-model",
        "pymatching-detector-error-model",
        "reference",
    )
    expected_artifact_ids = {matching.descriptor["artifact_id"]}
    trace_shards = trace["sampling"]["shards"]
    reference_shards = reference["sampling"]["shards"]
    if reference["sampling"]["total_shots"] != trace["sampling"]["total_shots"] or len(
        reference_shards
    ) != len(trace_shards):
        raise ValueError("reference sampling coverage differs from the trace")
    for trace_shard, reference_shard in zip(
        trace_shards, reference_shards, strict=True
    ):
        expected = {
            "shard_id": trace_shard["shard_id"],
            "shots": trace_shard["shots"],
            "trace_event_row_offset": trace_shard["event_row_offset"],
            "detector_artifact_id": trace_shard["detector_artifact_id"],
            "prediction_artifact_id": reference_shard["prediction_artifact_id"],
        }
        if reference_shard != expected:
            raise ValueError("reference shard identity or trace binding differs")
        prediction = require_stream_artifact(
            reference_artifacts,
            reference_shard["prediction_artifact_id"],
            "packed-reference-observable-prediction-stream",
            "reference",
        )
        descriptor = prediction.descriptor
        if (
            descriptor["rows"] != trace_shard["shots"]
            or descriptor["row_bytes"]
            != trace["dimensions"]["observable_bytes_per_shot"]
            or descriptor["bytes"]
            != trace_shard["shots"] * trace["dimensions"]["observable_bytes_per_shot"]
        ):
            raise ValueError("reference prediction stream dimensions differ")
        expected_artifact_ids.add(reference_shard["prediction_artifact_id"])
    if set(reference_artifacts) != expected_artifact_ids:
        raise ValueError("reference manifest contains missing or unknown artifacts")


def iter_stream_reference_predictions(
    trace_path: pathlib.Path,
    trace: dict[str, Any],
    trace_artifacts: dict[str, StreamArtifact],
    reference: dict[str, Any],
) -> Iterator[dict[str, Any]]:
    reference_by_detector = {
        shard["detector_artifact_id"]: shard
        for shard in reference["sampling"]["shards"]
    }
    if len(reference_by_detector) != len(reference["sampling"]["shards"]):
        raise ValueError("reference shards contain duplicate detector bindings")
    observable_bytes = reference["dimensions"]["observable_bytes_per_shot"]
    for event in iter_stream_trace_events(trace_path, trace, trace_artifacts):
        shard = reference_by_detector.get(event["detectors"]["artifact_id"])
        if shard is None:
            raise ValueError("reference has no prediction stream for a trace shard")
        shot_index = event["detectors"]["shot_index"]
        yield {field: event[field] for field in EVENT_IDENTITY_FIELDS} | {
            "prediction": {
                "artifact_id": shard["prediction_artifact_id"],
                "shot_index": shot_index,
                "byte_offset": shot_index * observable_bytes,
                "byte_count": observable_bytes,
                "bit_count": reference["dimensions"]["observables"],
            }
        }


def stream_row_validator(
    schema_path: pathlib.Path, definition: str
) -> jsonschema.Draft202012Validator:
    schema = read_json(schema_path, f"format-2 {definition} schema")
    validator_schema = {
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "$defs": schema["$defs"],
        "$ref": f"#/$defs/{definition}",
    }
    return jsonschema.Draft202012Validator(validator_schema)


def iter_validated_row_streams(
    manifest_path: pathlib.Path,
    manifest: dict[str, Any],
    schema_path: pathlib.Path,
    definition: str,
    record_kind: str,
    subject: str,
) -> Iterator[dict[str, Any]]:
    validator = stream_row_validator(schema_path, definition)
    for index, record in enumerate(
        stream_rows.iter_stream_records(
            manifest_path, manifest["streams"], record_kind, subject
        )
    ):
        try:
            validator.validate(record)
        except jsonschema.ValidationError as error:
            location = ".".join(str(part) for part in error.absolute_path)
            suffix = f" at {location}" if location else ""
            raise ValueError(
                f"invalid {subject} row {index}{suffix}: {error.message}"
            ) from error
        yield record


def stream_record_count(manifest: dict[str, Any]) -> int:
    return sum(descriptor["record_count"] for descriptor in manifest["streams"])


class RowDatabase:
    """Disk-backed exact stable-identity joins with bounded Python batches."""

    SOURCES = ("trace", "reference", "outcomes", "timings")

    def __init__(self, path: pathlib.Path, chunk_rows: int):
        self.chunk_rows = chunk_rows
        self.connection = sqlite3.connect(path)
        self.connection.execute("PRAGMA journal_mode = OFF")
        self.connection.execute("PRAGMA synchronous = OFF")
        self.connection.execute("PRAGMA temp_store = FILE")
        self.connection.execute("PRAGMA cache_size = -8192")
        for source in self.SOURCES:
            self.connection.execute(
                f"""
                CREATE TABLE {source} (
                    ordinal INTEGER NOT NULL UNIQUE,
                    event_id TEXT NOT NULL,
                    sample_id TEXT NOT NULL,
                    patch_id TEXT NOT NULL,
                    context_id INTEGER NOT NULL,
                    round_id INTEGER NOT NULL,
                    payload BLOB NOT NULL,
                    PRIMARY KEY (
                        event_id, sample_id, patch_id, context_id, round_id
                    )
                )
                """
            )
            self.connection.execute(
                f"CREATE INDEX {source}_ordinal ON {source} (ordinal)"
            )
        self.connection.execute(
            """
            CREATE TABLE result_rows (
                ordinal INTEGER PRIMARY KEY,
                payload BLOB NOT NULL
            )
            """
        )

    def close(self) -> None:
        self.connection.close()

    def ingest(
        self,
        source: str,
        records: Iterable[dict[str, Any]],
        subject: str,
        expected_count: int,
    ) -> None:
        if source not in self.SOURCES:
            raise ValueError(f"unsupported row source {source!r}")
        statement = (
            f"INSERT INTO {source} "
            "(ordinal, event_id, sample_id, patch_id, context_id, round_id, payload) "
            "VALUES (?, ?, ?, ?, ?, ?, ?)"
        )
        batch: list[tuple[Any, ...]] = []
        count = 0

        def flush() -> None:
            nonlocal batch
            if not batch:
                return
            try:
                self.connection.executemany(statement, batch)
            except sqlite3.IntegrityError as error:
                raise ValueError(
                    f"{subject} contains a duplicate stable event identity"
                ) from error
            batch = []

        for record in records:
            if not isinstance(record, dict):
                raise ValueError(f"{subject} contains a non-object record")
            key = event_key(record, subject)
            batch.append((count, *key, canonical_bytes(record)))
            count += 1
            if len(batch) == self.chunk_rows:
                flush()
        flush()
        self.connection.commit()
        if count != expected_count:
            raise ValueError(
                f"{subject} record count differs (expected {expected_count}, got {count})"
            )

    @staticmethod
    def _identity_join(left: str, right: str) -> str:
        return " AND ".join(
            f"{left}.{name} = {right}.{name}" for name in EVENT_IDENTITY_FIELDS
        )

    def require_exact_joins(self) -> None:
        labels = {
            "reference": "reference predictions",
            "outcomes": "decoder outcomes",
            "timings": "correction timings",
        }
        for source in self.SOURCES[1:]:
            trace_missing = self.connection.execute(
                f"""
                SELECT 1 FROM trace
                LEFT JOIN {source} ON {self._identity_join("trace", source)}
                WHERE {source}.event_id IS NULL LIMIT 1
                """
            ).fetchone()
            source_extra = self.connection.execute(
                f"""
                SELECT 1 FROM {source}
                LEFT JOIN trace ON {self._identity_join(source, "trace")}
                WHERE trace.event_id IS NULL LIMIT 1
                """
            ).fetchone()
            if trace_missing is not None or source_extra is not None:
                raise ValueError(
                    f"{labels[source]} stable event identities differ from the trace"
                )

    def iter_joined(self) -> Iterator[tuple[int, dict[str, Any], ...]]:
        joins = " ".join(
            f"JOIN {source} ON {self._identity_join('trace', source)}"
            for source in self.SOURCES[1:]
        )
        cursor = self.connection.execute(
            f"""
            SELECT trace.ordinal, trace.payload, reference.payload,
                   outcomes.payload, timings.payload
            FROM trace {joins}
            ORDER BY trace.ordinal
            """
        )
        while batch := cursor.fetchmany(self.chunk_rows):
            for ordinal, *payloads in batch:
                yield ordinal, *(json.loads(payload) for payload in payloads)

    def add_result_batch(self, rows: Sequence[tuple[int, dict[str, Any]]]) -> None:
        self.connection.executemany(
            "INSERT INTO result_rows (ordinal, payload) VALUES (?, ?)",
            ((ordinal, canonical_bytes(row)) for ordinal, row in rows),
        )

    def finish_results(self) -> None:
        self.connection.commit()

    def iter_results(self) -> Iterator[dict[str, Any]]:
        cursor = self.connection.execute(
            "SELECT payload FROM result_rows ORDER BY ordinal"
        )
        while batch := cursor.fetchmany(self.chunk_rows):
            for (payload,) in batch:
                yield json.loads(payload)


class SampleReader:
    """Bounded file-handle cache for already authenticated sample artifacts."""

    def __init__(self, artifacts: dict[str, StreamArtifact], maximum_open: int = 8):
        self.artifacts = artifacts
        self.maximum_open = maximum_open
        self.handles: OrderedDict[str, BinaryIO] = OrderedDict()

    def close(self) -> None:
        while self.handles:
            _, handle = self.handles.popitem(last=False)
            handle.close()

    def _handle(self, artifact_id: str) -> BinaryIO:
        handle = self.handles.pop(artifact_id, None)
        if handle is None:
            handle = self.artifacts[artifact_id].path.open("rb")
        self.handles[artifact_id] = handle
        if len(self.handles) > self.maximum_open:
            _, oldest = self.handles.popitem(last=False)
            oldest.close()
        return handle

    def read(
        self,
        reference: dict[str, Any],
        expected_bits: int,
        expected_kind: str,
        subject: str,
    ) -> bytes:
        if reference["bit_count"] != expected_bits:
            raise ValueError(f"{subject} bit count differs from the trace dimensions")
        artifact_id = reference["artifact_id"]
        artifact = self.artifacts.get(artifact_id)
        if artifact is None:
            raise ValueError(f"{subject} names an unknown artifact")
        descriptor = artifact.descriptor
        if descriptor.get("kind") != expected_kind:
            raise ValueError(f"{subject} names an artifact of the wrong kind")
        start = reference["byte_offset"]
        byte_count = reference["byte_count"]
        if "row_bytes" in descriptor and (
            byte_count != descriptor["row_bytes"]
            or start != reference["shot_index"] * descriptor["row_bytes"]
        ):
            raise ValueError(f"{subject} has a noncanonical sample offset")
        if start + byte_count > descriptor["bytes"]:
            raise ValueError(f"{subject} exceeds its artifact")
        handle = self._handle(artifact_id)
        handle.seek(start)
        data = handle.read(byte_count)
        if len(data) != byte_count:
            raise ValueError(f"{subject} sample is truncated")
        expected_sha256 = reference.get("sha256")
        if expected_sha256 is not None and sha256_bytes(data) != expected_sha256:
            raise ValueError(f"{subject} sample checksum differs")
        check_packed_bits(data, expected_bits, subject)
        return data


@dataclass
class AggregateState:
    offered: int = 0
    reference_failures: int = 0
    intrinsic_failures: int = 0
    intrinsic_trials: int = 0
    decoder_status: Counter[str] = field(default_factory=Counter)
    timing_status: Counter[str] = field(default_factory=Counter)
    combinations: Counter[tuple[bool, bool, bool, bool]] = field(
        default_factory=Counter
    )

    def add(self, row: dict[str, Any]) -> None:
        self.offered += 1
        self.reference_failures += int(row["reference_logical_error"])
        if row["intrinsic_logical_error"] is not None:
            self.intrinsic_trials += 1
            self.intrinsic_failures += int(row["intrinsic_logical_error"])
        self.decoder_status[row["decoder_status"]] += 1
        self.timing_status[row["timing_status"]] += 1
        flags = tuple(bool(row[cause]) for cause in FAILURE_CAUSES)
        self.combinations[flags] += 1

    def cause_count(self, cause: str) -> int:
        index = FAILURE_CAUSES.index(cause)
        return sum(count for flags, count in self.combinations.items() if flags[index])

    def union_count(self) -> int:
        return sum(count for flags, count in self.combinations.items() if any(flags))

    def intersections(self) -> dict[str, int]:
        result: dict[str, int] = {}
        for size in range(2, len(FAILURE_CAUSES) + 1):
            for selected in itertools.combinations(FAILURE_CAUSES, size):
                indices = [FAILURE_CAUSES.index(cause) for cause in selected]
                result["_and_".join(selected)] = sum(
                    count
                    for flags, count in self.combinations.items()
                    if all(flags[index] for index in indices)
                )
        return result

    def exclusive_combinations(self) -> list[dict[str, Any]]:
        return [
            {cause: flags[index] for index, cause in enumerate(FAILURE_CAUSES)}
            | {"count": self.combinations[flags]}
            for flags in itertools.product((False, True), repeat=len(FAILURE_CAUSES))
        ]


def build_stream_result_row(
    trace_event: dict[str, Any],
    prediction: dict[str, Any],
    outcome: dict[str, Any],
    timing: dict[str, Any],
    trace_samples: SampleReader,
    reference_samples: SampleReader,
    observable_bits: int,
) -> dict[str, Any]:
    key = event_key(trace_event, "trace event")
    for record, subject in (
        (prediction, "reference prediction"),
        (outcome, "decoder outcome"),
        (timing, "correction timing"),
    ):
        if event_key(record, subject) != key:
            raise ValueError(f"{subject} stable event identity differs from the trace")
    if trace_event["deadline_ns"] != trace_event["arrival_ns"] + 1000:
        raise ValueError("trace event does not carry the exact 1000 ns deadline")
    if (
        timing["arrival_ns"] != trace_event["arrival_ns"]
        or timing["deadline_ns"] != trace_event["deadline_ns"]
    ):
        raise ValueError("correction timing boundaries differ from the trace")

    actual = trace_samples.read(
        trace_event["observables"],
        observable_bits,
        "packed-observable-sample-stream",
        f"actual observables for {trace_event['event_id']}",
    )
    reference_prediction = reference_samples.read(
        prediction["prediction"],
        observable_bits,
        "packed-reference-observable-prediction-stream",
        f"reference prediction for {trace_event['event_id']}",
    )

    decoder_prediction: bytes | None = None
    intrinsic_error: bool | None = None
    if outcome["status"] == "decoded":
        if outcome["predicted_observables"] is None or outcome["reason"] is not None:
            raise ValueError("decoded outcome fields are inconsistent")
        decoder_prediction = canonical_observable_hex(
            outcome["predicted_observables"],
            observable_bits,
            f"decoder prediction for {trace_event['event_id']}",
        )
        intrinsic_error = decoder_prediction != actual
    elif outcome["predicted_observables"] is not None or not outcome["reason"]:
        raise ValueError("rejected or dropped decoder outcome fields are inconsistent")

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
            raise ValueError("completed correction timing fields are inconsistent")
    elif (
        timing["complete_correction_ns"] is not None
        or timing["complete_correction_latency_ns"] is not None
        or not timing["reason"]
    ):
        raise ValueError(
            "rejected or dropped correction timing fields are inconsistent"
        )

    late = (
        timing["status"] == "completed"
        and timing["complete_correction_ns"] >= trace_event["arrival_ns"] + 1000
    )
    rejected = outcome["status"] == "rejected" or timing["status"] == "rejected"
    dropped = outcome["status"] == "dropped" or timing["status"] == "dropped"
    logical_error = intrinsic_error is True
    return {field: trace_event[field] for field in EVENT_IDENTITY_FIELDS} | {
        "arrival_ns": trace_event["arrival_ns"],
        "deadline_ns": trace_event["deadline_ns"],
        "complete_correction_ns": timing["complete_correction_ns"],
        "complete_correction_latency_ns": timing["complete_correction_latency_ns"],
        "decoder_status": outcome["status"],
        "timing_status": timing["status"],
        "actual_observables": actual.hex(),
        "reference_predicted_observables": reference_prediction.hex(),
        "decoder_predicted_observables": (
            None if decoder_prediction is None else decoder_prediction.hex()
        ),
        "reference_logical_error": reference_prediction != actual,
        "intrinsic_logical_error": intrinsic_error,
        "logical_error": logical_error,
        "late": late,
        "rejected": rejected,
        "dropped": dropped,
        "operational_failure": any((logical_error, late, rejected, dropped)),
    }


def stream_aggregate_document(
    trace: dict[str, Any],
    reference: dict[str, Any],
    outcomes: dict[str, Any],
    timings: dict[str, Any],
    state: AggregateState,
    input_digests: dict[str, str],
    provenance: dict[str, dict[str, Any]],
) -> dict[str, Any]:
    total = state.offered
    metrics = {
        "reference_ler": binomial_metric(state.reference_failures, total),
        "intrinsic_ler": binomial_metric(
            state.intrinsic_failures, state.intrinsic_trials
        ),
        "late_rate": binomial_metric(state.cause_count("late"), total),
        "rejection_rate": binomial_metric(state.cause_count("rejected"), total),
        "drop_rate": binomial_metric(state.cause_count("dropped"), total),
        "operational_failure_rate": binomial_metric(state.union_count(), total),
    }
    validate_publication_intervals(metrics)
    document: dict[str, Any] = {
        "schema": "qshell-paper-result-aggregate",
        "format": STREAM_FORMAT,
        "evaluation_id": "pending",
        "inputs": {
            "trace_id": trace["trace_id"],
            "reference_id": reference["reference_id"],
            "mapping_id": outcomes["mapping"]["mapping_id"],
            "mapping_manifest_sha256": outcomes["mapping"]["manifest_sha256"],
            "outcomes_id": outcomes["outcomes_id"],
            "timings_id": timings["timings_id"],
            "sha256": input_digests,
        },
        "provenance": provenance,
        "producers": {
            "reference": reference["decoder"],
            "decoder": outcomes["decoder"],
            "timing": timings["producer"],
        },
        "experiment": trace["experiment"],
        "deadline": timings["boundary"],
        "counts": {
            "offered": total,
            "decoder_status": {
                status: state.decoder_status[status]
                for status in ("decoded", "rejected", "dropped")
            },
            "timing_status": {
                status: state.timing_status[status]
                for status in ("completed", "rejected", "dropped")
            },
            "intrinsic_evaluated": state.intrinsic_trials,
        },
        "metrics": metrics,
        "failure_accounting": {
            "operation": "set-union",
            "causes": list(FAILURE_CAUSES),
            "union_count": state.union_count(),
            "overlapping_event_count": sum(
                count for flags, count in state.combinations.items() if sum(flags) > 1
            ),
            "intersections": state.intersections(),
            "exclusive_combinations": state.exclusive_combinations(),
        },
    }
    document["evaluation_id"] = content_identity(document, "evaluation_id")
    return document


def copy_verified(
    source: pathlib.Path,
    destination: pathlib.Path,
    expected_bytes: int,
    expected_sha256: str,
) -> None:
    copy_exact(source, destination)
    if (
        destination.stat().st_size != expected_bytes
        or sha256_file(destination) != expected_sha256
    ):
        raise ValueError(f"input changed while being copied: {source}")


def copy_stream_input_files(
    manifest_path: pathlib.Path,
    streams: Sequence[dict[str, Any]],
    destination_root: pathlib.Path,
    subject: str,
) -> None:
    for descriptor in sorted(streams, key=lambda value: value["path"]):
        relative = normalized_relative_path(
            descriptor["path"], f"{subject} stream path"
        )
        if relative.as_posix() == "manifest.json":
            raise ValueError(f"{subject} stream path collides with its manifest")
        source = regular_child(manifest_path.parent, relative, f"{subject} stream")
        copy_verified(
            source,
            destination_root.joinpath(*relative.parts),
            descriptor["bytes"],
            descriptor["sha256"],
        )


def build_bundle_format2(args: argparse.Namespace) -> None:
    output = args.output
    prepare_output(output)
    try:
        trace, trace_schema = validate_contract(
            args.trace_manifest,
            args.schema_dir,
            STREAM_CONTRACTS["trace"],
            "Stim trace manifest",
            STREAM_FORMAT,
        )
        reference, reference_schema = validate_contract(
            args.reference_predictions,
            args.schema_dir,
            STREAM_CONTRACTS["reference"],
            "reference predictions",
            STREAM_FORMAT,
        )
        outcomes, outcomes_schema = validate_contract(
            args.decoder_outcomes,
            args.schema_dir,
            STREAM_CONTRACTS["outcomes"],
            "decoder outcomes",
            STREAM_FORMAT,
        )
        timings, timings_schema = validate_contract(
            args.correction_timings,
            args.schema_dir,
            STREAM_CONTRACTS["timings"],
            "correction timings",
            STREAM_FORMAT,
        )
        build_provenance = validate_versioned_provenance(
            args.build_provenance, "build provenance"
        )
        runtime_provenance = validate_versioned_provenance(
            args.runtime_provenance, "runtime provenance"
        )

        trace_artifacts = load_stream_artifacts(
            args.trace_manifest, trace["artifacts"], "trace"
        )
        reference_artifacts = load_stream_artifacts(
            args.reference_predictions, reference["artifacts"], "reference"
        )
        validate_stream_reference_bindings(
            args.trace_manifest,
            trace,
            trace_artifacts,
            reference,
            reference_artifacts,
        )
        if (
            outcomes["trace_id"] != trace["trace_id"]
            or timings["trace_id"] != trace["trace_id"]
        ):
            raise ValueError("decoder evidence binds a different trace")
        if outcomes["observables"] != {
            "count": trace["dimensions"]["observables"],
            "encoding": PACKED_ENCODING,
        }:
            raise ValueError("decoder outcome dimensions differ from the trace")
        if timings["boundary"] != {
            "start": "final-syndrome-available",
            "completion": "complete-correction-usable",
            "deadline_ns": 1000,
            "late_rule": "completion-at-or-after-deadline-is-late",
        }:
            raise ValueError(
                "correction timing boundary is not the frozen deadline contract"
            )

        expected_rows = trace["sampling"]["total_shots"]
        if (
            stream_record_count(outcomes) != expected_rows
            or stream_record_count(timings) != expected_rows
        ):
            raise ValueError("decoder evidence row counts differ from the trace")

        named_inputs = {
            "trace_manifest": args.trace_manifest,
            "reference_predictions": args.reference_predictions,
            "decoder_outcomes": args.decoder_outcomes,
            "correction_timings": args.correction_timings,
            "build_provenance": args.build_provenance,
            "runtime_provenance": args.runtime_provenance,
        }
        input_digests = {name: sha256_file(path) for name, path in named_inputs.items()}
        provenance = {
            "build": provenance_summary(
                build_provenance, input_digests["build_provenance"]
            ),
            "runtime": provenance_summary(
                runtime_provenance, input_digests["runtime_provenance"]
            ),
        }

        with tempfile.TemporaryDirectory(
            prefix="qshell-paper-result-join-"
        ) as temporary:
            database = RowDatabase(
                pathlib.Path(temporary) / "rows.sqlite", args.chunk_rows
            )
            trace_samples = SampleReader(trace_artifacts)
            reference_samples = SampleReader(reference_artifacts)
            try:
                database.ingest(
                    "trace",
                    iter_stream_trace_events(
                        args.trace_manifest, trace, trace_artifacts
                    ),
                    "trace events",
                    expected_rows,
                )
                database.ingest(
                    "reference",
                    iter_stream_reference_predictions(
                        args.trace_manifest,
                        trace,
                        trace_artifacts,
                        reference,
                    ),
                    "reference predictions",
                    expected_rows,
                )
                database.ingest(
                    "outcomes",
                    iter_validated_row_streams(
                        args.decoder_outcomes,
                        outcomes,
                        outcomes_schema,
                        "outcome",
                        "decoder-outcomes",
                        "decoder outcomes",
                    ),
                    "decoder outcomes",
                    expected_rows,
                )
                database.ingest(
                    "timings",
                    iter_validated_row_streams(
                        args.correction_timings,
                        timings,
                        timings_schema,
                        "timing",
                        "complete-correction-timings",
                        "correction timings",
                    ),
                    "correction timings",
                    expected_rows,
                )
                database.require_exact_joins()

                state = AggregateState()
                result_batch: list[tuple[int, dict[str, Any]]] = []
                expected_ordinal = 0
                for (
                    ordinal,
                    trace_event,
                    prediction,
                    outcome,
                    timing,
                ) in database.iter_joined():
                    if ordinal != expected_ordinal:
                        raise ValueError("trace event ordinals are not contiguous")
                    row = build_stream_result_row(
                        trace_event,
                        prediction,
                        outcome,
                        timing,
                        trace_samples,
                        reference_samples,
                        trace["dimensions"]["observables"],
                    )
                    state.add(row)
                    result_batch.append((ordinal, row))
                    expected_ordinal += 1
                    if len(result_batch) == args.chunk_rows:
                        database.add_result_batch(result_batch)
                        result_batch = []
                if result_batch:
                    database.add_result_batch(result_batch)
                database.finish_results()
                if expected_ordinal != expected_rows or state.offered != expected_rows:
                    raise ValueError("joined result coverage differs from the trace")

                aggregate = stream_aggregate_document(
                    trace,
                    reference,
                    outcomes,
                    timings,
                    state,
                    input_digests,
                    provenance,
                )
                raw_stream = stream_rows.write_stream(
                    output,
                    pathlib.PurePosixPath("raw/records.jsonl"),
                    database.iter_results(),
                    "events",
                    "paper-result-events",
                )
                raw: dict[str, Any] = {
                    "schema": "qshell-paper-result-events",
                    "format": STREAM_FORMAT,
                    "raw_id": "pending",
                    "evaluation_id": aggregate["evaluation_id"],
                    "streams": [raw_stream],
                }
                raw["raw_id"] = content_identity(raw, "raw_id")
                write_json(output / "raw.json", raw)
                write_raw_csv(output / "raw.csv", database.iter_results())
                write_json(output / "aggregate.json", aggregate)
                write_aggregate_csv(output / "aggregate.csv", aggregate["metrics"])
            finally:
                trace_samples.close()
                reference_samples.close()
                database.close()

        fixed_copies = {
            "inputs/trace/manifest.json": args.trace_manifest,
            "inputs/reference/manifest.json": args.reference_predictions,
            "inputs/decoder-outcomes/manifest.json": args.decoder_outcomes,
            "inputs/correction-timings/manifest.json": args.correction_timings,
            "inputs/build-provenance.json": args.build_provenance,
            "inputs/runtime-provenance.json": args.runtime_provenance,
            f"schemas/{STREAM_CONTRACTS['trace'].filename}": trace_schema,
            f"schemas/{STREAM_CONTRACTS['reference'].filename}": reference_schema,
            f"schemas/{STREAM_CONTRACTS['outcomes'].filename}": outcomes_schema,
            f"schemas/{STREAM_CONTRACTS['timings'].filename}": timings_schema,
        }
        for destination, source in fixed_copies.items():
            copy_verified(
                source,
                output / destination,
                source.stat().st_size,
                sha256_file(source),
            )
        for destination_root, artifacts in (
            (output / "inputs/trace", trace_artifacts),
            (output / "inputs/reference", reference_artifacts),
        ):
            for artifact in sorted(
                artifacts.values(), key=lambda value: value.descriptor["path"]
            ):
                descriptor = artifact.descriptor
                copy_verified(
                    artifact.path,
                    destination_root / descriptor["path"],
                    descriptor["bytes"],
                    descriptor["sha256"],
                )
        copy_stream_input_files(
            args.decoder_outcomes,
            outcomes["streams"],
            output / "inputs/decoder-outcomes",
            "decoder outcomes",
        )
        copy_stream_input_files(
            args.correction_timings,
            timings["streams"],
            output / "inputs/correction-timings",
            "correction timings",
        )

        files_before_manifest = all_regular_files(output)
        manifest: dict[str, Any] = {
            "schema": "qshell-paper-result-bundle",
            "format": STREAM_FORMAT,
            "bundle_id": "pending",
            "aggregator": {
                "name": "qshell-paper-result-bundle",
                "format": STREAM_FORMAT,
                "source_sha256": sha256_file(pathlib.Path(__file__)),
                "publication_statistics_sha256": sha256_file(
                    PUBLICATION_STATISTICS_SOURCE
                ),
                "artifact_stream_sha256": sha256_file(
                    pathlib.Path(artifact_stream.__file__)
                ),
                "row_stream_sha256": sha256_file(pathlib.Path(stream_rows.__file__)),
            },
            "evaluation_id": aggregate["evaluation_id"],
            "raw_id": raw["raw_id"],
            "inputs": {
                "trace_id": trace["trace_id"],
                "reference_id": reference["reference_id"],
                "mapping_id": outcomes["mapping"]["mapping_id"],
                "mapping_manifest_sha256": outcomes["mapping"]["manifest_sha256"],
                "outcomes_id": outcomes["outcomes_id"],
                "timings_id": timings["timings_id"],
            },
            "files": [file_descriptor(output, path) for path in files_before_manifest],
        }
        manifest["bundle_id"] = content_identity(manifest, "bundle_id")
        write_json(output / "manifest.json", manifest)

        sum_paths = all_regular_files(output)
        with (output / "SHA256SUMS").open("x", encoding="utf-8", newline="") as handle:
            for path in sum_paths:
                handle.write(
                    f"{sha256_file(path)}  {path.relative_to(output).as_posix()}\n"
                )
    except Exception:
        if output.exists():
            shutil.rmtree(output)
        raise


def build_bundle_format1(args: argparse.Namespace) -> None:
    output = args.output
    prepare_output(output)
    try:
        trace, trace_schema = validate_contract(
            args.trace_manifest,
            args.schema_dir,
            CONTRACTS["trace"],
            "Stim trace manifest",
        )
        reference, reference_schema = validate_contract(
            args.reference_predictions,
            args.schema_dir,
            CONTRACTS["reference"],
            "reference predictions",
        )
        outcomes, outcomes_schema = validate_contract(
            args.decoder_outcomes,
            args.schema_dir,
            CONTRACTS["outcomes"],
            "decoder outcomes",
        )
        timings, timings_schema = validate_contract(
            args.correction_timings,
            args.schema_dir,
            CONTRACTS["timings"],
            "correction timings",
        )
        build_provenance = validate_versioned_provenance(
            args.build_provenance, "build provenance"
        )
        runtime_provenance = validate_versioned_provenance(
            args.runtime_provenance, "runtime provenance"
        )

        trace_artifacts = load_artifacts(
            args.trace_manifest, trace["artifacts"], "trace"
        )
        reference_artifacts = load_artifacts(
            args.reference_predictions, reference["artifacts"], "reference"
        )
        validate_cross_bindings(
            args.trace_manifest,
            trace,
            trace_artifacts,
            reference,
            reference_artifacts,
            outcomes,
            timings,
        )
        rows = build_rows(
            trace, trace_artifacts, reference, reference_artifacts, outcomes, timings
        )

        named_inputs = {
            "trace_manifest": args.trace_manifest,
            "reference_predictions": args.reference_predictions,
            "decoder_outcomes": args.decoder_outcomes,
            "correction_timings": args.correction_timings,
            "build_provenance": args.build_provenance,
            "runtime_provenance": args.runtime_provenance,
        }
        input_digests = {name: sha256_file(path) for name, path in named_inputs.items()}
        provenance = {
            "build": provenance_summary(
                build_provenance, input_digests["build_provenance"]
            ),
            "runtime": provenance_summary(
                runtime_provenance, input_digests["runtime_provenance"]
            ),
        }
        aggregate = aggregate_document(
            trace,
            reference,
            outcomes,
            timings,
            rows,
            input_digests,
            provenance,
        )
        raw = raw_document(rows, aggregate["evaluation_id"])
        write_json(output / "raw.json", raw)
        write_raw_csv(output / "raw.csv", rows)
        write_json(output / "aggregate.json", aggregate)
        write_aggregate_csv(output / "aggregate.csv", aggregate["metrics"])

        fixed_copies = {
            "inputs/trace/manifest.json": args.trace_manifest,
            "inputs/reference/manifest.json": args.reference_predictions,
            "inputs/decoder-outcomes.json": args.decoder_outcomes,
            "inputs/correction-timings.json": args.correction_timings,
            "inputs/build-provenance.json": args.build_provenance,
            "inputs/runtime-provenance.json": args.runtime_provenance,
            f"schemas/{CONTRACTS['trace'].filename}": trace_schema,
            f"schemas/{CONTRACTS['reference'].filename}": reference_schema,
            f"schemas/{CONTRACTS['outcomes'].filename}": outcomes_schema,
            f"schemas/{CONTRACTS['timings'].filename}": timings_schema,
        }
        for destination, source in fixed_copies.items():
            copy_exact(source, output / destination)
        for _, path, _ in trace_artifacts.values():
            relative = path.relative_to(args.trace_manifest.parent)
            copy_exact(path, output / "inputs/trace" / relative)
        for _, path, _ in reference_artifacts.values():
            relative = path.relative_to(args.reference_predictions.parent)
            copy_exact(path, output / "inputs/reference" / relative)

        files_before_manifest = all_regular_files(output)
        manifest: dict[str, Any] = {
            "schema": "qshell-paper-result-bundle",
            "format": FORMAT,
            "bundle_id": "pending",
            "aggregator": {
                "name": "qshell-paper-result-bundle",
                "format": FORMAT,
                "source_sha256": sha256_file(pathlib.Path(__file__)),
                "publication_statistics_sha256": sha256_file(
                    PUBLICATION_STATISTICS_SOURCE
                ),
            },
            "evaluation_id": aggregate["evaluation_id"],
            "raw_id": raw["raw_id"],
            "inputs": {
                "trace_id": trace["trace_id"],
                "reference_id": reference["reference_id"],
                "mapping_id": outcomes["mapping"]["mapping_id"],
                "mapping_manifest_sha256": outcomes["mapping"]["manifest_sha256"],
                "outcomes_id": outcomes["outcomes_id"],
                "timings_id": timings["timings_id"],
            },
            "files": [file_descriptor(output, path) for path in files_before_manifest],
        }
        manifest["bundle_id"] = content_identity(manifest, "bundle_id")
        write_json(output / "manifest.json", manifest)

        sum_paths = all_regular_files(output)
        with (output / "SHA256SUMS").open("x", encoding="utf-8", newline="") as handle:
            for path in sum_paths:
                handle.write(
                    f"{sha256_file(path)}  {path.relative_to(output).as_posix()}\n"
                )
    except Exception:
        if output.exists():
            shutil.rmtree(output)
        raise


def build_bundle(args: argparse.Namespace) -> None:
    trace = read_json(args.trace_manifest, "Stim trace manifest")
    format_value = trace.get("format")
    if format_value == FORMAT:
        build_bundle_format1(args)
    elif format_value == STREAM_FORMAT:
        build_bundle_format2(args)
    else:
        raise ValueError(f"Stim trace manifest format {format_value!r} is unsupported")


def validate_bundle(bundle: pathlib.Path) -> None:
    if bundle.is_symlink() or not bundle.is_dir():
        raise ValueError(f"bundle must be a directory: {bundle}")
    sums_path = bundle / "SHA256SUMS"
    if sums_path.is_symlink() or not sums_path.is_file():
        raise ValueError("bundle has no regular SHA256SUMS file")
    entries: dict[str, str] = {}
    for raw_line in sums_path.read_text(encoding="utf-8").splitlines():
        match = SUM_LINE_RE.fullmatch(raw_line)
        if match is None:
            raise ValueError("SHA256SUMS contains a malformed line")
        digest, name = match.groups()
        normalized_relative_path(name, "SHA256SUMS path")
        if name in entries:
            raise ValueError("SHA256SUMS contains a duplicate path")
        entries[name] = digest
    actual_files = {
        path.relative_to(bundle).as_posix(): path
        for path in all_regular_files(bundle)
        if path != sums_path
    }
    if entries.keys() != actual_files.keys():
        raise ValueError("SHA256SUMS does not cover exactly the bundle files")
    for name, path in actual_files.items():
        if sha256_file(path) != entries[name]:
            raise ValueError(f"bundle checksum mismatch: {name}")

    manifest = read_json(bundle / "manifest.json", "bundle manifest")
    bundle_format = manifest.get("format")
    if (
        manifest.get("schema") != "qshell-paper-result-bundle"
        or bundle_format not in SUPPORTED_FORMATS
        or manifest.get("bundle_id") != content_identity(manifest, "bundle_id")
    ):
        raise ValueError("bundle manifest identity is invalid")
    described_items = manifest.get("files", [])
    described = {item["path"]: item for item in described_items}
    expected_described = actual_files.keys() - {"manifest.json"}
    if len(described) != len(described_items) or described.keys() != expected_described:
        raise ValueError("bundle manifest file inventory is incomplete")
    for name, descriptor in described.items():
        path = actual_files[name]
        if descriptor != file_descriptor(bundle, path):
            raise ValueError(f"bundle manifest descriptor mismatch: {name}")

    raw = read_json(bundle / "raw.json", "raw result")
    aggregate = read_json(bundle / "aggregate.json", "aggregate result")
    validate_publication_intervals(aggregate.get("metrics"))
    if (
        raw.get("format") != bundle_format
        or aggregate.get("format") != bundle_format
        or raw.get("raw_id") != content_identity(raw, "raw_id")
    ):
        raise ValueError("raw result identity is invalid")
    if aggregate.get("evaluation_id") != content_identity(aggregate, "evaluation_id"):
        raise ValueError("aggregate result identity is invalid")
    if bundle_format == STREAM_FORMAT:
        if "events" in raw or set(raw) != {
            "schema",
            "format",
            "raw_id",
            "evaluation_id",
            "streams",
        }:
            raise ValueError("format-2 raw result must be artifact backed")
        raw_count = sum(
            1
            for _ in stream_rows.iter_stream_records(
                bundle / "raw.json",
                raw["streams"],
                "paper-result-events",
                "raw result",
            )
        )
        if raw_count != aggregate.get("counts", {}).get("offered"):
            raise ValueError("raw result row count differs from the aggregate")
    if (
        manifest["evaluation_id"] != aggregate["evaluation_id"]
        or manifest["raw_id"] != raw["raw_id"]
        or raw["evaluation_id"] != aggregate["evaluation_id"]
    ):
        raise ValueError("bundle result identities disagree")


def default_schema_dir() -> pathlib.Path:
    configured = os.environ.get("QSHELL_EVALUATION_SCHEMA_DIR")
    if configured:
        return pathlib.Path(configured)
    return pathlib.Path(__file__).resolve().parents[2] / "contracts"


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="qshell-paper-result-bundle", description=__doc__
    )
    subparsers = parser.add_subparsers(dest="command", required=True)
    build = subparsers.add_parser(
        "build", help="validate evidence and build an immutable bundle"
    )
    build.add_argument("--trace-manifest", required=True, type=pathlib.Path)
    build.add_argument("--reference-predictions", required=True, type=pathlib.Path)
    build.add_argument("--decoder-outcomes", required=True, type=pathlib.Path)
    build.add_argument("--correction-timings", required=True, type=pathlib.Path)
    build.add_argument("--build-provenance", required=True, type=pathlib.Path)
    build.add_argument("--runtime-provenance", required=True, type=pathlib.Path)
    build.add_argument("--schema-dir", type=pathlib.Path, default=default_schema_dir())
    build.add_argument("--output", required=True, type=pathlib.Path)
    build.add_argument(
        "--chunk-rows",
        type=int,
        default=DEFAULT_CHUNK_ROWS,
        help=(
            "maximum in-memory join batch rows "
            f"(default {DEFAULT_CHUNK_ROWS}, maximum {MAX_CHUNK_ROWS})"
        ),
    )
    validate = subparsers.add_parser(
        "validate", help="verify checksums and identities in a bundle"
    )
    validate.add_argument("--bundle", required=True, type=pathlib.Path)
    args = parser.parse_args(list(argv))
    chunk_rows = getattr(args, "chunk_rows", DEFAULT_CHUNK_ROWS)
    if chunk_rows < 1 or chunk_rows > MAX_CHUNK_ROWS:
        parser.error(f"--chunk-rows must be between 1 and {MAX_CHUNK_ROWS}")
    return args


def main(argv: Iterable[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    try:
        if args.command == "build":
            build_bundle(args)
        else:
            validate_bundle(args.bundle)
    except (OSError, ValueError, jsonschema.ValidationError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
