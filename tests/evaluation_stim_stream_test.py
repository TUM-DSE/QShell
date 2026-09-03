#!/usr/bin/env python3
"""Format-2 Stim/PyMatching stream contracts and bounded-memory benchmark."""

from __future__ import annotations

import argparse
import json
import math
import pathlib
import resource
import shutil
import stat
import sys
import tempfile
from collections.abc import Callable, Iterable, Iterator
from typing import Any
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "tools/evaluation"))

import artifact_stream  # noqa: E402
import evaluate_stim_contract as contract  # noqa: E402
import generate_stim_trace as trace_generator  # noqa: E402

PEAK_MEMORY_CEILING_MIB = 192
MEMORY_BENCHMARK_SHOTS = 100_000
MAX_TRACE_MANIFEST_BYTES = 128 * 1024
MAX_REFERENCE_MANIFEST_BYTES = 64 * 1024


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def expect_value_error(action: Callable[[], Any], subject: str) -> None:
    try:
        action()
    except ValueError:
        return
    raise AssertionError(f"{subject} was not rejected")


def read_object(path: pathlib.Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    require(isinstance(value, dict), f"{path} must contain an object")
    return value


def stream_descriptors(manifest: dict[str, Any]) -> Iterator[dict[str, Any]]:
    return (artifact for artifact in manifest["artifacts"] if "rows" in artifact)


def assert_stream_descriptor(
    descriptor: dict[str, Any], *, rows: int, row_bytes: int
) -> None:
    require(descriptor["rows"] == rows, "stream row count")
    require(descriptor["row_bytes"] == row_bytes, "stream row width")
    require(descriptor["bytes"] == rows * row_bytes, "stream exact bytes")
    require(descriptor["chunk_rows"] == artifact_stream.STREAM_BATCH_ROWS, "chunk rows")
    require(
        len(descriptor["chunks"])
        == math.ceil(rows / artifact_stream.STREAM_BATCH_ROWS),
        "chunk count",
    )
    expected_rows = 0
    expected_bytes = 0
    for index, chunk in enumerate(descriptor["chunks"]):
        chunk_rows = min(artifact_stream.STREAM_BATCH_ROWS, rows - expected_rows)
        require(chunk["index"] == index, "chunk index")
        require(chunk["row_offset"] == expected_rows, "chunk row offset")
        require(chunk["rows"] == chunk_rows, "chunk rows")
        require(chunk["byte_offset"] == expected_bytes, "chunk byte offset")
        require(chunk["bytes"] == chunk_rows * row_bytes, "chunk bytes")
        require(len(chunk["sha256"]) == 64, "chunk SHA-256")
        expected_rows += chunk_rows
        expected_bytes += chunk["bytes"]
    require(expected_rows == rows and expected_bytes == descriptor["bytes"], "coverage")
    require(len(descriptor["sha256"]) == 64, "whole-file SHA-256")


def tree_hashes(root: pathlib.Path) -> dict[str, tuple[int, str]]:
    return {
        path.relative_to(root).as_posix(): artifact_stream.hash_file(path)
        for path in sorted(root.rglob("*"))
        if path.is_file()
    }


def make_tree_writable(root: pathlib.Path) -> None:
    root.chmod(root.stat().st_mode | stat.S_IWUSR)
    for path in root.rglob("*"):
        path.chmod(path.stat().st_mode | stat.S_IWUSR)


def assert_format2_bundle(distance: int, bundle: pathlib.Path) -> None:
    trace_path = bundle / "trace/manifest.json"
    reference_path = bundle / "reference/manifest.json"
    trace_schema = bundle / "schema/evaluation-trace-manifest-2.schema.json"
    reference_schema = bundle / "schema/evaluation-reference-predictions-2.schema.json"
    with mock.patch.object(
        pathlib.Path,
        "read_bytes",
        side_effect=AssertionError("format-2 must not use whole-file read_bytes"),
    ):
        trace_generator.validate_manifest(
            trace_path, trace_schema, trace_generator.stim.__version__
        )
        contract.validate_reference(
            trace_path, trace_schema, reference_path, reference_schema
        )

    trace = read_object(trace_path)
    reference = read_object(reference_path)
    require(trace["format"] == 2 and "events" not in trace, "artifact-backed events")
    require(
        reference["format"] == 2 and "predictions" not in reference,
        "artifact-backed predictions",
    )
    require(trace["experiment"]["distance"] == distance, "trace distance")
    require(trace["experiment"]["rounds"] == distance, "trace rounds")
    require(trace["generator"]["batch_shots"] == 4096, "trace fixed batch")
    require(trace["sample_offsets"] == trace_generator.SAMPLE_OFFSETS, "sample offsets")
    require(reference["decoder"]["batch_shots"] == 4096, "reference fixed batch")
    require(trace["sampling"]["total_shots"] == 8, "small trace shots")
    require(reference["sampling"]["total_shots"] == 8, "small reference shots")

    trace_artifacts = {item["artifact_id"]: item for item in trace["artifacts"]}
    reference_artifacts = {item["artifact_id"]: item for item in reference["artifacts"]}
    assert_stream_descriptor(
        trace_artifacts["events"],
        rows=8,
        row_bytes=trace_generator.EVENT_RECORD.size,
    )
    expected_row_offset = 0
    first_event: dict[str, Any] | None = None
    last_event: dict[str, Any] | None = None
    event_count = 0
    for event in trace_generator.iter_format2_events(trace_path, trace):
        if first_event is None:
            first_event = event
        last_event = event
        require(event["event_row_offset"] == event_count, "event row offset")
        require(
            event["event_byte_offset"]
            == event_count * trace_generator.EVENT_RECORD.size,
            "event byte offset",
        )
        require(
            event["deadline_ns"] - event["arrival_ns"] == 1000,
            "event deadline",
        )
        event_count += 1
    require(
        event_count == 8 and first_event is not None and last_event is not None,
        "events",
    )
    require(
        first_event["sample_id"] == "shard-0000/shot-000000000000",
        "first deterministic sample identity",
    )
    require(
        first_event["event_id"] == "patch-0000/shard-0000/shot-000000000000",
        "first deterministic event identity",
    )
    require(
        last_event["sample_id"] == "shard-0001/shot-000000000003",
        "last deterministic sample identity",
    )

    for shard in trace["sampling"]["shards"]:
        require(shard["event_row_offset"] == expected_row_offset, "shard row offset")
        require(
            shard["event_byte_offset"]
            == expected_row_offset * trace_generator.EVENT_RECORD.size,
            "shard byte offset",
        )
        assert_stream_descriptor(
            trace_artifacts[shard["detector_artifact_id"]],
            rows=shard["shots"],
            row_bytes=trace["dimensions"]["detector_bytes_per_shot"],
        )
        assert_stream_descriptor(
            trace_artifacts[shard["observable_artifact_id"]],
            rows=shard["shots"],
            row_bytes=trace["dimensions"]["observable_bytes_per_shot"],
        )
        expected_row_offset += shard["shots"]
    require(expected_row_offset == 8, "shard event coverage")
    for trace_shard, reference_shard in zip(
        trace["sampling"]["shards"],
        reference["sampling"]["shards"],
        strict=True,
    ):
        require(
            reference_shard["trace_event_row_offset"]
            == trace_shard["event_row_offset"],
            "reference event offset binding",
        )
        assert_stream_descriptor(
            reference_artifacts[reference_shard["prediction_artifact_id"]],
            rows=trace_shard["shots"],
            row_bytes=trace["dimensions"]["observable_bytes_per_shot"],
        )
    prediction_count = 0
    for prediction in contract.iter_format2_prediction_references(
        trace_path, trace, reference
    ):
        shot_index = prediction["prediction"]["shot_index"]
        require(
            prediction["prediction"]["byte_offset"]
            == shot_index * trace["dimensions"]["observable_bytes_per_shot"],
            "prediction byte offset",
        )
        prediction_count += 1
    require(prediction_count == 8, "prediction identity coverage")

    with tempfile.TemporaryDirectory() as temporary:
        root = pathlib.Path(temporary)
        corrupt_trace = root / "trace"
        shutil.copytree(trace_path.parent, corrupt_trace)
        make_tree_writable(corrupt_trace)
        corrupt_manifest_path = corrupt_trace / "manifest.json"
        corrupt_manifest = read_object(corrupt_manifest_path)
        detector = next(
            descriptor
            for descriptor in corrupt_manifest["artifacts"]
            if descriptor["kind"] == "packed-detector-sample-stream"
        )
        detector_path = corrupt_trace / detector["path"]
        with detector_path.open("r+b") as stream:
            original = stream.read(1)
            require(bool(original), "detector stream must not be empty")
            stream.seek(0)
            stream.write(bytes([original[0] ^ 1]))
        expect_value_error(
            lambda: trace_generator.validate_manifest(
                corrupt_manifest_path,
                trace_schema,
                trace_generator.stim.__version__,
            ),
            "corrupt format-2 chunk",
        )

        metadata_trace = root / "metadata-trace"
        shutil.copytree(trace_path.parent, metadata_trace)
        make_tree_writable(metadata_trace)
        metadata_manifest_path = metadata_trace / "manifest.json"
        metadata_manifest = read_object(metadata_manifest_path)
        event_descriptor = next(
            descriptor
            for descriptor in metadata_manifest["artifacts"]
            if descriptor["artifact_id"] == "events"
        )
        event_descriptor["chunks"][0]["row_offset"] = 1
        metadata_manifest["trace_id"] = "sha256:" + trace_generator.sha256_bytes(
            trace_generator.canonical_bytes(
                trace_generator.stream_trace_identity(metadata_manifest)
            )
        )
        trace_generator.write_json(metadata_manifest_path, metadata_manifest)
        expect_value_error(
            lambda: trace_generator.validate_manifest(
                metadata_manifest_path,
                trace_schema,
                trace_generator.stim.__version__,
            ),
            "noncanonical format-2 chunk metadata",
        )

        corrupt_reference = root / "reference"
        shutil.copytree(reference_path.parent, corrupt_reference)
        make_tree_writable(corrupt_reference)
        corrupt_reference_path = corrupt_reference / "manifest.json"
        corrupt_reference_manifest = read_object(corrupt_reference_path)
        prediction = next(
            descriptor
            for descriptor in corrupt_reference_manifest["artifacts"]
            if descriptor["kind"] == "packed-reference-observable-prediction-stream"
        )
        prediction_path = corrupt_reference / prediction["path"]
        with prediction_path.open("r+b") as stream:
            original = stream.read(1)
            require(bool(original), "prediction stream must not be empty")
            stream.seek(0)
            stream.write(bytes([original[0] ^ 1]))
        expect_value_error(
            lambda: contract.validate_reference(
                trace_path,
                trace_schema,
                corrupt_reference_path,
                reference_schema,
            ),
            "corrupt format-2 prediction chunk",
        )


def assert_deterministic_generation(
    config: pathlib.Path,
    trace_schema: pathlib.Path,
    reference_schema: pathlib.Path,
) -> None:
    with tempfile.TemporaryDirectory() as temporary:
        root = pathlib.Path(temporary)
        first_trace = root / "first-trace"
        second_trace = root / "second-trace"
        first_reference = root / "first-reference"
        second_reference = root / "second-reference"
        with mock.patch.object(
            pathlib.Path,
            "read_bytes",
            side_effect=AssertionError("format-2 must not use whole-file read_bytes"),
        ):
            trace_generator.generate(config, first_trace)
            trace_generator.generate(config, second_trace)
            trace_generator.validate_manifest(
                first_trace / "manifest.json",
                trace_schema,
                trace_generator.stim.__version__,
            )
            contract.generate_reference(
                first_trace / "manifest.json",
                trace_schema,
                reference_schema,
                first_reference,
            )
            contract.generate_reference(
                second_trace / "manifest.json",
                trace_schema,
                reference_schema,
                second_reference,
            )
        require(tree_hashes(first_trace) == tree_hashes(second_trace), "trace bytes")
        require(
            tree_hashes(first_reference) == tree_hashes(second_reference),
            "reference bytes",
        )


def memory_config(source: pathlib.Path) -> dict[str, Any]:
    config = read_object(source)
    config["sampling"]["shards"] = [config["sampling"]["shards"][0]]
    config["sampling"]["shards"][0]["shots"] = MEMORY_BENCHMARK_SHOTS
    config["trace"]["patches"] = [config["trace"]["patches"][0]]
    config["trace"]["patches"][0]["arrival_stride_ns"] = 1
    config["evaluation"]["name"] = "stim-format-2-memory-benchmark"
    return config


def run_memory_benchmark(
    config_path: pathlib.Path,
    trace_schema: pathlib.Path,
    reference_schema: pathlib.Path,
) -> None:
    with tempfile.TemporaryDirectory() as temporary:
        root = pathlib.Path(temporary)
        config = root / "config.json"
        trace = root / "trace"
        reference = root / "reference"
        trace_generator.write_json(config, memory_config(config_path))
        with mock.patch.object(
            pathlib.Path,
            "read_bytes",
            side_effect=AssertionError("format-2 must not use whole-file read_bytes"),
        ):
            trace_generator.generate(config, trace)
            trace_generator.validate_manifest(
                trace / "manifest.json",
                trace_schema,
                trace_generator.stim.__version__,
            )
            contract.generate_reference(
                trace / "manifest.json", trace_schema, reference_schema, reference
            )
            contract.validate_reference(
                trace / "manifest.json",
                trace_schema,
                reference / "manifest.json",
                reference_schema,
            )
        trace_manifest = read_object(trace / "manifest.json")
        reference_manifest = read_object(reference / "manifest.json")
        require(
            trace_manifest["sampling"]["total_shots"] == MEMORY_BENCHMARK_SHOTS,
            "benchmark trace rows",
        )
        require(
            reference_manifest["sampling"]["total_shots"] == MEMORY_BENCHMARK_SHOTS,
            "benchmark prediction rows",
        )
        for descriptor in stream_descriptors(trace_manifest):
            assert_stream_descriptor(
                descriptor,
                rows=MEMORY_BENCHMARK_SHOTS,
                row_bytes=descriptor["row_bytes"],
            )
        for descriptor in stream_descriptors(reference_manifest):
            assert_stream_descriptor(
                descriptor,
                rows=MEMORY_BENCHMARK_SHOTS,
                row_bytes=descriptor["row_bytes"],
            )
        trace_size, _ = artifact_stream.hash_file(trace / "manifest.json")
        reference_size, _ = artifact_stream.hash_file(reference / "manifest.json")
        require(trace_size <= MAX_TRACE_MANIFEST_BYTES, "bounded trace metadata")
        require(
            reference_size <= MAX_REFERENCE_MANIFEST_BYTES,
            "bounded reference metadata",
        )
        events = trace_generator.iter_format2_events(
            trace / "manifest.json", trace_manifest
        )
        count = sum(1 for _ in events)
        require(count == MEMORY_BENCHMARK_SHOTS, "streamed benchmark event count")

    peak_rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    peak_mib = peak_rss / (1024 * 1024 if sys.platform == "darwin" else 1024)
    require(
        peak_mib <= PEAK_MEMORY_CEILING_MIB,
        f"peak memory {peak_mib:.1f} MiB exceeds {PEAK_MEMORY_CEILING_MIB} MiB",
    )
    print(
        "STIM_FORMAT2_MEMORY_PASS "
        f"shots={MEMORY_BENCHMARK_SHOTS} peak_mib={peak_mib:.1f} "
        f"ceiling_mib={PEAK_MEMORY_CEILING_MIB}"
    )


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--distance", type=int, choices=(3, 9))
    parser.add_argument("--bundle", type=pathlib.Path)
    parser.add_argument("--config", required=True, type=pathlib.Path)
    parser.add_argument("--trace-schema", required=True, type=pathlib.Path)
    parser.add_argument("--reference-schema", required=True, type=pathlib.Path)
    parser.add_argument("--memory-benchmark", action="store_true")
    args = parser.parse_args(list(argv))
    if args.memory_benchmark:
        if args.distance is not None or args.bundle is not None:
            parser.error("the memory benchmark does not accept --distance/--bundle")
    elif args.distance is None or args.bundle is None:
        parser.error("format-2 bundle checks require --distance and --bundle")
    return args


def main(argv: Iterable[str] = sys.argv[1:]) -> int:
    args = parse_args(argv)
    if args.memory_benchmark:
        run_memory_benchmark(args.config, args.trace_schema, args.reference_schema)
    else:
        assert_format2_bundle(args.distance, args.bundle)
        assert_deterministic_generation(
            args.config, args.trace_schema, args.reference_schema
        )
        print(f"STIM_FORMAT2_D{args.distance}_PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
