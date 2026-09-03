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
import sys
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from decimal import Context, Decimal, ROUND_HALF_EVEN, localcontext
from typing import Any

import jsonschema

FORMAT = 1
EVENT_IDENTITY_FIELDS = (
    "event_id",
    "sample_id",
    "patch_id",
    "context_id",
    "round_id",
)
FAILURE_CAUSES = ("logical_error", "late", "rejected", "dropped")
PACKED_ENCODING = "packed-little-endian-bits"
WILSON_CONFIDENCE = "0.95"
WILSON_Z = Decimal("1.959963984540054")
DECIMAL_CONTEXT = Context(prec=80, rounding=ROUND_HALF_EVEN)
HEX_RE = re.compile(r"^(?:[0-9a-f]{2})+$")
SUM_LINE_RE = re.compile(r"^([0-9a-f]{64})  ([A-Za-z0-9._/-]+)$")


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
        or value.get("format") != FORMAT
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


def decimal_text(value: Decimal) -> str:
    text = format(value, "f")
    if "." in text:
        text = text.rstrip("0").rstrip(".")
    return "0" if text in {"", "-0"} else text


def exact_rate(failures: int, trials: int) -> dict[str, Any]:
    if failures < 0 or trials < 0 or failures > trials:
        raise ValueError("binomial counts are invalid")
    if trials == 0:
        return {"numerator": failures, "denominator": trials, "decimal": None}
    with localcontext(DECIMAL_CONTEXT):
        decimal = Decimal(failures) / Decimal(trials)
    return {
        "numerator": failures,
        "denominator": trials,
        "decimal": decimal_text(decimal),
    }


def wilson_95(failures: int, trials: int) -> dict[str, Any]:
    """Return a deterministic high-precision two-sided Wilson score interval."""
    if failures < 0 or trials < 0 or failures > trials:
        raise ValueError("binomial counts are invalid")
    result: dict[str, Any] = {
        "method": "wilson-score",
        "confidence": WILSON_CONFIDENCE,
        "z": decimal_text(WILSON_Z),
        "decimal_precision": DECIMAL_CONTEXT.prec,
        "lower": None,
        "upper": None,
    }
    if trials == 0:
        return result
    with localcontext(DECIMAL_CONTEXT):
        n = Decimal(trials)
        p = Decimal(failures) / n
        z2 = WILSON_Z * WILSON_Z
        denominator = Decimal(1) + z2 / n
        center = (p + z2 / (Decimal(2) * n)) / denominator
        radicand = p * (Decimal(1) - p) / n + z2 / (Decimal(4) * n * n)
        half_width = WILSON_Z * radicand.sqrt() / denominator
        lower = max(Decimal(0), center - half_width)
        upper = min(Decimal(1), center + half_width)
    result["lower"] = decimal_text(lower)
    result["upper"] = decimal_text(upper)
    return result


def binomial_metric(failures: int, trials: int) -> dict[str, Any]:
    return {
        "failures": failures,
        "trials": trials,
        "rate": exact_rate(failures, trials),
        "interval": wilson_95(failures, trials),
    }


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


def write_raw_csv(path: pathlib.Path, rows: Sequence[dict[str, Any]]) -> None:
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


def build_bundle(args: argparse.Namespace) -> None:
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
    if (
        manifest.get("schema") != "qshell-paper-result-bundle"
        or manifest.get("format") != FORMAT
        or manifest.get("bundle_id") != content_identity(manifest, "bundle_id")
    ):
        raise ValueError("bundle manifest identity is invalid")
    described = {item["path"]: item for item in manifest.get("files", [])}
    expected_described = actual_files.keys() - {"manifest.json"}
    if described.keys() != expected_described:
        raise ValueError("bundle manifest file inventory is incomplete")
    for name, descriptor in described.items():
        path = actual_files[name]
        if descriptor != file_descriptor(bundle, path):
            raise ValueError(f"bundle manifest descriptor mismatch: {name}")

    raw = read_json(bundle / "raw.json", "raw result")
    aggregate = read_json(bundle / "aggregate.json", "aggregate result")
    if raw.get("raw_id") != content_identity(raw, "raw_id"):
        raise ValueError("raw result identity is invalid")
    if aggregate.get("evaluation_id") != content_identity(aggregate, "evaluation_id"):
        raise ValueError("aggregate result identity is invalid")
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
    validate = subparsers.add_parser(
        "validate", help="verify checksums and identities in a bundle"
    )
    validate.add_argument("--bundle", required=True, type=pathlib.Path)
    return parser.parse_args(list(argv))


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
