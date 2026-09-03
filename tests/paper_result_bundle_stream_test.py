#!/usr/bin/env python3
"""Format-2 immutable bundle, strict join, and bounded-memory checks."""

from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import resource
import shutil
import struct
import subprocess
import sys
import tempfile
from collections.abc import Iterable, Iterator
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "tools/evaluation"))

import artifact_stream  # noqa: E402
import stream_rows  # noqa: E402

TRACE_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-trace-manifest-2.json"
)
REFERENCE_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-reference-predictions-2.json"
)
OUTCOMES_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-decoder-outcomes-2.json"
)
TIMINGS_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-correction-timings-2.json"
)
EVENT_RECORD = struct.Struct("<IQ")
MEMORY_ROWS = 100_000
MEMORY_CEILING_MIB = 192
IDENTITY_FIELDS = ("event_id", "sample_id", "patch_id", "context_id", "round_id")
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
TIMING_BOUNDARY = {
    "start": "final-syndrome-available",
    "completion": "complete-correction-usable",
    "deadline_ns": 1000,
    "late_rule": "completion-at-or-after-deadline-is-late",
}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def canonical_bytes(value: Any) -> bytes:
    return json.dumps(
        value,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=True,
        allow_nan=False,
    ).encode("utf-8")


def identity(value: dict[str, Any], field: str) -> str:
    body = {key: item for key, item in value.items() if key != field}
    return "sha256:" + hashlib.sha256(canonical_bytes(body)).hexdigest()


def write_json(path: pathlib.Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(value, sort_keys=True, indent=2, ensure_ascii=True) + "\n",
        encoding="utf-8",
    )


def read_json(path: pathlib.Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    require(isinstance(value, dict), f"{path} must contain an object")
    return value


def add_blob(
    root: pathlib.Path,
    artifacts: list[dict[str, Any]],
    artifact_id: str,
    kind: str,
    relative: str,
    data: bytes,
) -> None:
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    artifacts.append(
        {
            "artifact_id": artifact_id,
            "kind": kind,
            "path": relative,
            "bytes": len(data),
            "sha256": hashlib.sha256(data).hexdigest(),
        }
    )


def add_fixed_stream(
    root: pathlib.Path,
    artifacts: list[dict[str, Any]],
    artifact_id: str,
    kind: str,
    relative: str,
    row_bytes: int,
    chunks: Iterable[bytes],
) -> None:
    path = root / relative
    with artifact_stream.FixedRecordWriter(path, row_bytes=row_bytes) as writer:
        for chunk in chunks:
            writer.write_rows(chunk)
        descriptor = writer.finish()
    artifacts.append(
        {
            "artifact_id": artifact_id,
            "kind": kind,
            "path": relative,
        }
        | descriptor
    )


def repeated_bytes(value: int, rows: int) -> Iterator[bytes]:
    for start in range(0, rows, artifact_stream.STREAM_BATCH_ROWS):
        count = min(artifact_stream.STREAM_BATCH_ROWS, rows - start)
        yield bytes([value]) * count


def event_bytes(rows: int) -> Iterator[bytes]:
    for start in range(0, rows, artifact_stream.STREAM_BATCH_ROWS):
        count = min(artifact_stream.STREAM_BATCH_ROWS, rows - start)
        data = bytearray(count * EVENT_RECORD.size)
        for offset in range(count):
            index = start + offset
            arrival = 2000 * index if rows <= 4 else index
            EVENT_RECORD.pack_into(data, offset * EVENT_RECORD.size, index, arrival)
        yield bytes(data)


def observable_bytes(rows: int) -> Iterator[bytes]:
    if rows <= 4:
        yield bytes((0, 1, 0, 1))[:rows]
    else:
        yield from repeated_bytes(0, rows)


def prediction_bytes(rows: int) -> Iterator[bytes]:
    if rows <= 4:
        yield bytes((0, 0, 0, 1))[:rows]
    else:
        yield from repeated_bytes(0, rows)


def build_trace(root: pathlib.Path, rows: int) -> tuple[pathlib.Path, dict[str, Any]]:
    root.mkdir(parents=True)
    artifacts: list[dict[str, Any]] = []
    add_blob(
        root,
        artifacts,
        "generation-config",
        "generation-config",
        "artifacts/config.json",
        b"{}\n",
    )
    add_blob(
        root,
        artifacts,
        "stim-circuit",
        "stim-circuit",
        "artifacts/circuit.stim",
        b"fixture circuit\n",
    )
    add_blob(
        root,
        artifacts,
        "detector-error-model",
        "stim-detector-error-model",
        "artifacts/circuit.dem",
        b"fixture detector error model\n",
    )
    add_blob(
        root,
        artifacts,
        "detector-coordinates",
        "stim-detector-coordinates",
        "artifacts/detector-coordinates.json",
        b"{}\n",
    )
    add_fixed_stream(
        root,
        artifacts,
        "detectors-fixture-shard",
        "packed-detector-sample-stream",
        "artifacts/fixture-shard.detectors.b8",
        1,
        repeated_bytes(0, rows),
    )
    add_fixed_stream(
        root,
        artifacts,
        "observables-fixture-shard",
        "packed-observable-sample-stream",
        "artifacts/fixture-shard.observables.b8",
        1,
        observable_bytes(rows),
    )
    add_fixed_stream(
        root,
        artifacts,
        "events",
        "stim-event-stream",
        "artifacts/events.bin",
        EVENT_RECORD.size,
        event_bytes(rows),
    )
    artifact_by_id = {item["artifact_id"]: item for item in artifacts}
    trace: dict[str, Any] = {
        "$schema": TRACE_SCHEMA_ID,
        "schema": "qshell-stim-trace-manifest",
        "format": 2,
        "trace_id": "pending",
        "generator": {
            "name": "qshell-stim-trace-generator",
            "format": 2,
            "stim_version": "fixture",
            "configuration_sha256": artifact_by_id["generation-config"]["sha256"],
            "batch_shots": 4096,
        },
        "experiment": {
            "circuit_family": "surface_code:rotated_memory_z",
            "code_family": "surface",
            "basis": "z",
            "distance": 3,
            "rounds": 3,
            "noise": {
                "after_clifford_depolarization": 0.001,
                "before_round_data_depolarization": 0.001,
                "before_measure_flip_probability": 0.001,
                "after_reset_flip_probability": 0.001,
            },
            "detector_error_model": {
                "decompose_errors": True,
                "flatten_loops": False,
                "allow_gauge_detectors": False,
                "approximate_disjoint_errors": False,
                "ignore_decomposition_failures": False,
                "block_decomposition_from_introducing_remnant_edges": False,
            },
        },
        "workload_contract": {
            "work_unit": "one-stim-shot",
            "stim_rounds_per_work_unit": 3,
            "deadline_ns": 1000,
            "deadline_boundary": "completion-at-or-after-deadline-is-late",
            "patch_context_mapping": "one-memory-patch-per-context-and-logical-qubit",
        },
        "dimensions": {
            "qubits": 1,
            "measurements": 1,
            "detectors": 1,
            "observables": 1,
            "detector_bytes_per_shot": 1,
            "observable_bytes_per_shot": 1,
        },
        "bit_ordering": {
            "encoding": "packed-little-endian-bits",
            "sample_layout": "shot-major-contiguous",
            "detector_bits": "Detector index i is bit (i mod 8) of byte floor(i / 8), least-significant bit first, within one shot.",
            "observable_bits": "Observable index i is bit (i mod 8) of byte floor(i / 8), least-significant bit first, within one shot.",
            "padding_bits": "Unused high bits in each shot's final byte are zero.",
        },
        "event_identity": EVENT_IDENTITY,
        "sample_offsets": SAMPLE_OFFSETS,
        "event_stream": {
            "artifact_id": "events",
            "encoding": "little-endian-u32-round-id-u64-arrival-ns",
            "row_bytes": EVENT_RECORD.size,
        },
        "sampling": {
            "total_shots": rows,
            "shards": [
                {
                    "shard_id": "fixture-shard",
                    "seed": 1,
                    "shots": rows,
                    "patch_id": "fixture-patch",
                    "event_row_offset": 0,
                    "event_byte_offset": 0,
                    "detector_artifact_id": "detectors-fixture-shard",
                    "observable_artifact_id": "observables-fixture-shard",
                }
            ],
        },
        "artifacts": artifacts,
        "patches": [
            {
                "patch_id": "fixture-patch",
                "context_id": 1,
                "request_time_ns": 0,
                "shard_id": "fixture-shard",
            }
        ],
    }
    trace["trace_id"] = identity(trace, "trace_id")
    path = root / "manifest.json"
    write_json(path, trace)
    return path, trace


def build_reference(
    root: pathlib.Path,
    rows: int,
    trace_path: pathlib.Path,
    trace: dict[str, Any],
) -> tuple[pathlib.Path, dict[str, Any]]:
    root.mkdir(parents=True)
    artifacts: list[dict[str, Any]] = []
    add_blob(
        root,
        artifacts,
        "pymatching-detector-error-model",
        "pymatching-detector-error-model",
        "artifacts/matching.dem",
        b"fixture matching detector error model\n",
    )
    add_fixed_stream(
        root,
        artifacts,
        "predictions-fixture-shard",
        "packed-reference-observable-prediction-stream",
        "artifacts/fixture-shard.predictions.b8",
        1,
        prediction_bytes(rows),
    )
    trace_artifacts = {item["artifact_id"]: item for item in trace["artifacts"]}
    reference: dict[str, Any] = {
        "$schema": REFERENCE_SCHEMA_ID,
        "schema": "qshell-reference-observable-predictions",
        "format": 2,
        "reference_id": "pending",
        "trace": {
            "trace_id": trace["trace_id"],
            "manifest_sha256": hashlib.sha256(trace_path.read_bytes()).hexdigest(),
            "circuit_sha256": trace_artifacts["stim-circuit"]["sha256"],
            "source_detector_error_model_sha256": trace_artifacts[
                "detector-error-model"
            ]["sha256"],
        },
        "decoder": {
            "name": "pymatching",
            "version": "fixture",
            "algorithm": "minimum-weight-perfect-matching",
            "enable_correlations": False,
            "source_sha256": "a" * 64,
            "embedded_stim_revision": "b" * 40,
            "matching_dem_options": {
                "decompose_errors": True,
                "flatten_loops": False,
                "allow_gauge_detectors": False,
                "approximate_disjoint_errors": False,
                "ignore_decomposition_failures": False,
                "block_decomposition_from_introducing_remnant_edges": False,
            },
            "batch_shots": 4096,
        },
        "dimensions": {
            "detectors": 1,
            "observables": 1,
            "observable_bytes_per_shot": 1,
            "encoding": "packed-little-endian-bits",
        },
        "prediction_identity": {
            "scheme": "trace-shard-shot-v1",
            "event_identity": "inherited-from-trace-shard-and-shot",
            "stream_order": "manifest-shard-order-then-shot-index",
            "offset_rule": "byte_offset=shot_index*observable_bytes_per_shot",
        },
        "sampling": {
            "total_shots": rows,
            "shards": [
                {
                    "shard_id": "fixture-shard",
                    "shots": rows,
                    "trace_event_row_offset": 0,
                    "detector_artifact_id": "detectors-fixture-shard",
                    "prediction_artifact_id": "predictions-fixture-shard",
                }
            ],
        },
        "artifacts": artifacts,
    }
    reference["reference_id"] = identity(reference, "reference_id")
    path = root / "manifest.json"
    write_json(path, reference)
    return path, reference


def stable_identity(index: int) -> dict[str, Any]:
    shard_id = "fixture-shard"
    patch_id = "fixture-patch"
    return {
        "event_id": f"{patch_id}/{shard_id}/shot-{index:012d}",
        "sample_id": f"{shard_id}/shot-{index:012d}",
        "patch_id": patch_id,
        "context_id": 1,
        "round_id": index,
    }


def outcome_records(rows: int) -> Iterator[dict[str, Any]]:
    for index in range(rows):
        if rows <= 4 and index == 2:
            status, prediction, reason = "rejected", None, "capacity"
        elif rows <= 4 and index == 3:
            status, prediction, reason = "dropped", None, "transport"
        else:
            status, prediction, reason = "decoded", "00", None
        yield stable_identity(index) | {
            "status": status,
            "predicted_observables": prediction,
            "reason": reason,
        }


def timing_records(rows: int) -> Iterator[dict[str, Any]]:
    for index in range(rows):
        arrival = 2000 * index if rows <= 4 else index
        if rows <= 4 and index == 1:
            status, completion, latency, reason = (
                "completed",
                arrival + 1000,
                1000,
                None,
            )
        elif rows <= 4 and index == 2:
            status, completion, latency, reason = "rejected", None, None, "capacity"
        elif rows <= 4 and index == 3:
            status, completion, latency, reason = "dropped", None, None, "transport"
        else:
            status, completion, latency, reason = (
                "completed",
                arrival + 100,
                100,
                None,
            )
        yield stable_identity(index) | {
            "arrival_ns": arrival,
            "deadline_ns": arrival + 1000,
            "status": status,
            "complete_correction_ns": completion,
            "complete_correction_latency_ns": latency,
            "reason": reason,
        }


def write_domain_manifest(
    root: pathlib.Path,
    rows: Iterable[dict[str, Any]],
    *,
    trace_id: str,
    kind: str,
    split: bool = False,
) -> pathlib.Path:
    root.mkdir(parents=True)
    if kind == "outcomes":
        schema_id = OUTCOMES_SCHEMA_ID
        schema_name = "qshell-decoder-observable-outcomes"
        identity_field = "outcomes_id"
        record_kind = "decoder-outcomes"
    else:
        schema_id = TIMINGS_SCHEMA_ID
        schema_name = "qshell-complete-correction-timings"
        identity_field = "timings_id"
        record_kind = "complete-correction-timings"

    if split:
        materialized = list(rows)
        groups = [materialized[::2], materialized[1::2]]
    else:
        groups = [rows]
    streams = []
    for index, group in enumerate(groups):
        streams.append(
            stream_rows.write_stream(
                root,
                pathlib.PurePosixPath(f"streams/part-{index}.jsonl"),
                group,
                f"part-{index}",
                record_kind,
            )
        )

    if kind == "outcomes":
        manifest: dict[str, Any] = {
            "$schema": schema_id,
            "schema": schema_name,
            "format": 2,
            identity_field: "pending",
            "trace_id": trace_id,
            "mapping": {
                "mapping_id": "sha256:" + "c" * 64,
                "manifest_sha256": "d" * 64,
            },
            "decoder": {
                "decoder_family": "fixture",
                "implementation": "fixture-decoder",
                "artifact_id": "fixture-decoder-artifact",
                "source_revision": "0123456789abcdef",
            },
            "observables": {
                "count": 1,
                "encoding": "packed-little-endian-bits",
            },
            "streams": streams,
        }
    else:
        manifest = {
            "$schema": schema_id,
            "schema": schema_name,
            "format": 2,
            identity_field: "pending",
            "trace_id": trace_id,
            "producer": {
                "name": "fixture-runtime",
                "source": "fixture",
                "source_sha256": "e" * 64,
            },
            "boundary": TIMING_BOUNDARY,
            "streams": streams,
        }
    manifest[identity_field] = identity(manifest, identity_field)
    path = root / "manifest.json"
    write_json(path, manifest)
    return path


def build_fixture(root: pathlib.Path, rows: int, split: bool) -> pathlib.Path:
    fixture = root / "fixture"
    trace_path, trace = build_trace(fixture / "trace", rows)
    build_reference(fixture / "reference", rows, trace_path, trace)
    write_domain_manifest(
        fixture / "outcomes",
        outcome_records(rows),
        trace_id=trace["trace_id"],
        kind="outcomes",
        split=split,
    )
    write_domain_manifest(
        fixture / "timings",
        timing_records(rows),
        trace_id=trace["trace_id"],
        kind="timings",
        split=split,
    )
    write_json(
        fixture / "build-provenance.json", {"schema": "fixture-build", "format": 1}
    )
    write_json(
        fixture / "runtime-provenance.json",
        {"schema": "fixture-runtime", "format": 1},
    )
    return fixture


def command(
    program: pathlib.Path,
    fixture: pathlib.Path,
    schema_dir: pathlib.Path,
    output: pathlib.Path,
    chunk_rows: int = 2,
) -> list[str]:
    return [
        str(program),
        "build",
        "--trace-manifest",
        str(fixture / "trace/manifest.json"),
        "--reference-predictions",
        str(fixture / "reference/manifest.json"),
        "--decoder-outcomes",
        str(fixture / "outcomes/manifest.json"),
        "--correction-timings",
        str(fixture / "timings/manifest.json"),
        "--build-provenance",
        str(fixture / "build-provenance.json"),
        "--runtime-provenance",
        str(fixture / "runtime-provenance.json"),
        "--schema-dir",
        str(schema_dir),
        "--chunk-rows",
        str(chunk_rows),
        "--output",
        str(output),
    ]


def run(
    arguments: list[str], expect_success: bool = True
) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(
        arguments,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if expect_success and result.returncode != 0:
        raise AssertionError(
            f"command failed ({result.returncode}): {' '.join(arguments)}\n{result.stderr}"
        )
    if not expect_success and result.returncode == 0:
        raise AssertionError(f"command unexpectedly succeeded: {' '.join(arguments)}")
    return result


def copy_fixture(source: pathlib.Path, destination: pathlib.Path) -> None:
    shutil.copytree(source, destination, copy_function=shutil.copyfile)


def domain_rows(path: pathlib.Path, record_kind: str) -> list[dict[str, Any]]:
    manifest = read_json(path)
    return list(
        stream_rows.iter_stream_records(
            path, manifest["streams"], record_kind, "fixture"
        )
    )


def rewrite_domain_rows(
    path: pathlib.Path,
    records: Iterable[dict[str, Any]],
    record_kind: str,
    identity_field: str,
) -> None:
    manifest = read_json(path)
    for descriptor in manifest["streams"]:
        (path.parent / descriptor["path"]).unlink()
    descriptor = stream_rows.write_stream(
        path.parent,
        pathlib.PurePosixPath("streams/rewritten.jsonl"),
        records,
        "rewritten",
        record_kind,
    )
    manifest["streams"] = [descriptor]
    manifest[identity_field] = identity(manifest, identity_field)
    write_json(path, manifest)


def raw_rows(bundle: pathlib.Path) -> list[dict[str, Any]]:
    manifest_path = bundle / "raw.json"
    manifest = read_json(manifest_path)
    return list(
        stream_rows.iter_stream_records(
            manifest_path,
            manifest["streams"],
            "paper-result-events",
            "raw output",
        )
    )


def assert_metrics(bundle: pathlib.Path) -> None:
    aggregate = read_json(bundle / "aggregate.json")
    expected = {
        "reference_ler": (1, 4),
        "intrinsic_ler": (1, 2),
        "late_rate": (1, 4),
        "rejection_rate": (1, 4),
        "drop_rate": (1, 4),
        "operational_failure_rate": (3, 4),
    }
    require(aggregate["format"] == 2, "format-2 aggregate")
    for name, counts in expected.items():
        metric = aggregate["metrics"][name]
        require((metric["failures"], metric["trials"]) == counts, f"{name} counts")
        require(metric["interval"]["method"] == "wilson-score", f"{name} Wilson")
        require(
            set(metric["interval"])
            == {
                "method",
                "confidence",
                "z",
                "decimal_precision",
                "lower",
                "upper",
            },
            f"{name} sole interval",
        )
    accounting = aggregate["failure_accounting"]
    require(accounting["union_count"] == 3, "set-union count")
    require(accounting["overlapping_event_count"] == 1, "overlap count")
    require(accounting["intersections"]["logical_error_and_late"] == 1, "intersection")
    require(len(accounting["exclusive_combinations"]) == 16, "exclusive combinations")

    rows = raw_rows(bundle)
    require(len(rows) == 4, "raw row count")
    require(
        [row["event_id"] for row in rows]
        == [stable_identity(index)["event_id"] for index in range(4)],
        "raw rows retain trace order",
    )
    require(rows[1]["late"] and rows[1]["logical_error"], "late equality overlap")
    require(
        rows[1]["complete_correction_ns"] == rows[1]["arrival_ns"] + 1000,
        "completion at arrival plus 1000 ns fixture",
    )
    raw = read_json(bundle / "raw.json")
    require(
        "events" not in raw and raw["streams"][0]["record_count"] == 4,
        "bounded raw manifest",
    )
    for schema in (
        "evaluation-trace-manifest-2.schema.json",
        "evaluation-reference-predictions-2.schema.json",
        "evaluation-decoder-outcomes-2.schema.json",
        "evaluation-correction-timings-2.schema.json",
    ):
        require((bundle / "schemas" / schema).is_file(), f"retained schema {schema}")


def assert_rejection(
    program: pathlib.Path,
    schema_dir: pathlib.Path,
    fixture: pathlib.Path,
    root: pathlib.Path,
    name: str,
    expected_text: str,
) -> None:
    failure = run(
        command(program, fixture, schema_dir, root / f"{name}-output"),
        expect_success=False,
    )
    require(expected_text in failure.stderr, f"{name} diagnostic: {failure.stderr}")
    require(not (root / f"{name}-output").exists(), f"{name} left partial output")


def run_fixture_checks(
    program: pathlib.Path, schema_dir: pathlib.Path, output: pathlib.Path
) -> None:
    with tempfile.TemporaryDirectory(prefix="qshell-format2-bundle-test-") as text:
        root = pathlib.Path(text)
        fixture = build_fixture(root / "base", 4, split=True)
        first = root / "first"
        second = root / "second"
        run(command(program, fixture, schema_dir, first, chunk_rows=1))
        run(command(program, fixture, schema_dir, second, chunk_rows=3))
        run([str(program), "validate", "--bundle", str(first)])
        require(
            {
                path.relative_to(first).as_posix(): hashlib.sha256(
                    path.read_bytes()
                ).hexdigest()
                for path in first.rglob("*")
                if path.is_file()
            }
            == {
                path.relative_to(second).as_posix(): hashlib.sha256(
                    path.read_bytes()
                ).hexdigest()
                for path in second.rglob("*")
                if path.is_file()
            },
            "join chunk boundaries changed bundle bytes",
        )
        assert_metrics(first)

        reordered = root / "reordered"
        copy_fixture(fixture, reordered)
        outcomes_path = reordered / "outcomes/manifest.json"
        timings_path = reordered / "timings/manifest.json"
        outcomes = domain_rows(outcomes_path, "decoder-outcomes")
        timings = domain_rows(timings_path, "complete-correction-timings")
        rewrite_domain_rows(
            outcomes_path,
            reversed(outcomes),
            "decoder-outcomes",
            "outcomes_id",
        )
        rewrite_domain_rows(
            timings_path,
            reversed(timings),
            "complete-correction-timings",
            "timings_id",
        )
        reordered_output = root / "reordered-output"
        run(command(program, reordered, schema_dir, reordered_output))
        require(
            (first / "raw/records.jsonl").read_bytes()
            == (reordered_output / "raw/records.jsonl").read_bytes(),
            "producer row order changed stable output order",
        )

        corrupt = root / "corrupt"
        copy_fixture(fixture, corrupt)
        corrupt_manifest = read_json(corrupt / "outcomes/manifest.json")
        corrupt_path = corrupt / "outcomes" / corrupt_manifest["streams"][0]["path"]
        with corrupt_path.open("r+b") as handle:
            original = handle.read(1)
            handle.seek(0)
            handle.write(bytes([original[0] ^ 1]))
        assert_rejection(program, schema_dir, corrupt, root, "corrupt", "checksum")

        chunk = root / "chunk"
        copy_fixture(fixture, chunk)
        chunk_path = chunk / "timings/manifest.json"
        chunk_manifest = read_json(chunk_path)
        chunk_manifest["streams"][0]["chunks"][0]["byte_offset"] = 1
        chunk_manifest["timings_id"] = identity(chunk_manifest, "timings_id")
        write_json(chunk_path, chunk_manifest)
        assert_rejection(program, schema_dir, chunk, root, "chunk", "offsets")

        duplicate = root / "duplicate"
        copy_fixture(fixture, duplicate)
        duplicate_path = duplicate / "outcomes/manifest.json"
        duplicate_rows = domain_rows(duplicate_path, "decoder-outcomes")
        duplicate_rows[-1] = dict(duplicate_rows[0])
        rewrite_domain_rows(
            duplicate_path,
            duplicate_rows,
            "decoder-outcomes",
            "outcomes_id",
        )
        assert_rejection(
            program,
            schema_dir,
            duplicate,
            root,
            "duplicate",
            "duplicate stable event identity",
        )

        wrong_identity = root / "wrong-identity"
        copy_fixture(fixture, wrong_identity)
        wrong_path = wrong_identity / "timings/manifest.json"
        wrong_rows = domain_rows(wrong_path, "complete-correction-timings")
        wrong_rows[-1]["event_id"] = "fixture-patch/fixture-shard/shot-999999999999"
        rewrite_domain_rows(
            wrong_path,
            wrong_rows,
            "complete-correction-timings",
            "timings_id",
        )
        assert_rejection(
            program,
            schema_dir,
            wrong_identity,
            root,
            "wrong-identity",
            "stable event identities differ",
        )

        bad_timing = root / "bad-timing"
        copy_fixture(fixture, bad_timing)
        bad_timing_path = bad_timing / "timings/manifest.json"
        bad_timing_rows = domain_rows(bad_timing_path, "complete-correction-timings")
        bad_timing_rows[0]["complete_correction_latency_ns"] += 1
        rewrite_domain_rows(
            bad_timing_path,
            bad_timing_rows,
            "complete-correction-timings",
            "timings_id",
        )
        assert_rejection(
            program,
            schema_dir,
            bad_timing,
            root,
            "bad-timing",
            "timing fields are inconsistent",
        )

        bad_reference = root / "bad-reference"
        copy_fixture(fixture, bad_reference)
        reference = read_json(bad_reference / "reference/manifest.json")
        prediction = next(
            artifact
            for artifact in reference["artifacts"]
            if artifact["kind"] == "packed-reference-observable-prediction-stream"
        )
        prediction_path = bad_reference / "reference" / prediction["path"]
        with prediction_path.open("r+b") as handle:
            original = handle.read(1)
            handle.seek(0)
            handle.write(bytes([original[0] ^ 1]))
        assert_rejection(
            program,
            schema_dir,
            bad_reference,
            root,
            "bad-reference",
            "checksum",
        )

        shutil.copytree(first, output)
    print("PAPER_RESULT_BUNDLE_FORMAT2_PASS")


def run_memory_check(program: pathlib.Path, schema_dir: pathlib.Path) -> None:
    with tempfile.TemporaryDirectory(prefix="qshell-format2-bundle-memory-") as text:
        root = pathlib.Path(text)
        fixture = build_fixture(root / "input", MEMORY_ROWS, split=False)
        output = root / "output"
        run(command(program, fixture, schema_dir, output, chunk_rows=4096))
        peak_rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
        peak_mib = peak_rss / (1024 * 1024 if sys.platform == "darwin" else 1024)
        require(
            peak_mib <= MEMORY_CEILING_MIB,
            f"join peak memory {peak_mib:.1f} MiB exceeds {MEMORY_CEILING_MIB} MiB",
        )
        aggregate = read_json(output / "aggregate.json")
        raw = read_json(output / "raw.json")
        require(aggregate["counts"]["offered"] == MEMORY_ROWS, "100k offered rows")
        require(raw["streams"][0]["record_count"] == MEMORY_ROWS, "100k raw rows")
        require(
            (output / "raw.json").stat().st_size < 16 * 1024, "bounded raw metadata"
        )
        run([str(program), "validate", "--bundle", str(output)])
    print(
        "PAPER_RESULT_BUNDLE_FORMAT2_MEMORY_PASS "
        f"rows={MEMORY_ROWS} peak_mib={peak_mib:.1f} ceiling_mib={MEMORY_CEILING_MIB}"
    )


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--program", required=True, type=pathlib.Path)
    parser.add_argument("--schema-dir", required=True, type=pathlib.Path)
    parser.add_argument("--output", type=pathlib.Path)
    parser.add_argument("--memory-benchmark", action="store_true")
    args = parser.parse_args(list(argv))
    if args.memory_benchmark and args.output is not None:
        parser.error("the memory benchmark does not accept --output")
    if not args.memory_benchmark and args.output is None:
        parser.error("fixture checks require --output")
    return args


def main(argv: Iterable[str] = sys.argv[1:]) -> int:
    args = parse_args(argv)
    if args.memory_benchmark:
        run_memory_check(args.program, args.schema_dir)
    else:
        assert args.output is not None
        run_fixture_checks(args.program, args.schema_dir, args.output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
