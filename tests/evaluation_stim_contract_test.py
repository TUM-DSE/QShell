#!/usr/bin/env python3
"""End-to-end checks for reference decoding and logical-failure joins."""

from __future__ import annotations

import argparse
import contextlib
import copy
import io
import json
import pathlib
import shutil
import sys
import tempfile
from collections.abc import Callable, Iterable
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "tools/evaluation"))

import evaluate_stim_contract as contract  # noqa: E402


SCHEMA_FILES = {
    "trace": "evaluation-trace-manifest.schema.json",
    "reference": "evaluation-reference-predictions.schema.json",
    "mapping": "evaluation-decoder-mapping.schema.json",
    "outcomes": "evaluation-decoder-outcomes.schema.json",
    "timings": "evaluation-correction-timings.schema.json",
    "metrics": "evaluation-logical-metrics.schema.json",
}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def expect_value_error(action: Callable[[], Any], subject: str) -> None:
    try:
        action()
    except ValueError:
        return
    raise AssertionError(f"{subject} was not rejected")


def write_manifest(path: pathlib.Path, value: dict[str, Any], id_field: str) -> None:
    value[id_field] = contract.identity(value, id_field)
    contract.write_json(path, value)


def add_test_artifact(
    root: pathlib.Path,
    artifact_id: str,
    filename: str,
    value: dict[str, Any],
) -> dict[str, Any]:
    data = json.dumps(value, sort_keys=True, indent=2).encode("utf-8") + b"\n"
    path = root / "artifacts" / filename
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return {
        "artifact_id": artifact_id,
        "path": f"artifacts/{filename}",
        "bytes": len(data),
        "sha256": contract.sha256_bytes(data),
    }


def build_mapping(
    trace: dict[str, Any], output: pathlib.Path
) -> tuple[dict[str, Any], pathlib.Path]:
    producer = {
        "decoder_family": "contract-test",
        "implementation": f"observable-fixture-d{trace['experiment']['distance']}",
        "artifact_id": "contract-test-only-not-a-hardware-mapping",
        "source_revision": "unpublished-test-fixture",
    }
    detector_artifact = add_test_artifact(
        output,
        "detector-map",
        "detector-map.json",
        {
            "test_only": True,
            "interface": contract.DETECTOR_MAPPING_INTERFACE,
            "trace_contract": contract.trace_binding(trace),
        },
    )
    correction_artifact = add_test_artifact(
        output,
        "correction-map",
        "correction-map.json",
        {
            "test_only": True,
            "interface": contract.CORRECTION_MAPPING_INTERFACE,
            "observable_count": trace["dimensions"]["observables"],
        },
    )
    mapping: dict[str, Any] = {
        "$schema": contract.MAPPING_SCHEMA_ID,
        "schema": contract.MAPPING_SCHEMA_NAME,
        "format": contract.FORMAT,
        "mapping_id": "pending",
        "producer": producer,
        "trace_contract": contract.trace_binding(trace),
        "interfaces": {
            "detector_input": {
                "interface": contract.DETECTOR_MAPPING_INTERFACE,
                "artifact": detector_artifact,
            },
            "correction_output": {
                "interface": contract.CORRECTION_MAPPING_INTERFACE,
                "artifact": correction_artifact,
            },
        },
        "validation": {
            "method": "contract-test-identity-mapping",
            "detector_mapping_complete": True,
            "observable_mapping_complete": True,
            "elementary_faults_checked": 1,
            "sampled_shots_checked": len(trace["events"]),
        },
    }
    path = output / "manifest.json"
    write_manifest(path, mapping, "mapping_id")
    return mapping, path


def flipped_observable(value: bytes) -> bytes:
    require(bool(value), "observable payload must not be empty")
    result = bytearray(value)
    result[0] ^= 1
    return bytes(result)


def build_outcomes(
    trace: dict[str, Any],
    trace_artifacts: dict[str, bytes],
    mapping: dict[str, Any],
    mapping_path: pathlib.Path,
    output_path: pathlib.Path,
) -> dict[str, Any]:
    statuses = (
        "decoded",
        "decoded",
        "decoded",
        "rejected",
        "dropped",
        "rejected",
        "decoded",
        "decoded",
    )
    require(len(trace["events"]) == len(statuses), "smoke trace must have eight events")
    rows: list[dict[str, Any]] = []
    for index, event in enumerate(trace["events"]):
        status = statuses[index]
        actual = contract.trace_observable_bytes(trace, trace_artifacts, event)
        prediction: str | None = None
        reason: str | None = None
        if status == "decoded":
            if index in {1, 6}:
                actual = flipped_observable(actual)
            prediction = actual.hex()
        else:
            reason = f"contract-test-{status}"
        rows.append(
            contract.expected_event_identity(event)
            | {
                "status": status,
                "predicted_observables": prediction,
                "reason": reason,
            }
        )

    outcomes: dict[str, Any] = {
        "$schema": contract.OUTCOMES_SCHEMA_ID,
        "schema": contract.OUTCOMES_SCHEMA_NAME,
        "format": contract.FORMAT,
        "outcomes_id": "pending",
        "trace_id": trace["trace_id"],
        "mapping": {
            "mapping_id": mapping["mapping_id"],
            "manifest_sha256": contract.sha256_bytes(mapping_path.read_bytes()),
        },
        "decoder": mapping["producer"],
        "observables": {
            "count": trace["dimensions"]["observables"],
            "encoding": contract.OBSERVABLE_ENCODING,
        },
        # Reverse producer order to prove that joins use stable identities.
        "outcomes": list(reversed(rows)),
    }
    write_manifest(output_path, outcomes, "outcomes_id")
    return outcomes


def build_timing_input(
    trace: dict[str, Any], evaluator_path: pathlib.Path, output_path: pathlib.Path
) -> None:
    evaluator = contract.read_json(evaluator_path, "evaluator result")
    by_event = contract.join_events(trace["events"], evaluator["events"], "evaluator")
    timing_specs: tuple[tuple[str, int | None], ...] = (
        ("completed", 999),
        ("completed", 1000),
        ("completed", 1001),
        ("rejected", None),
        ("dropped", None),
        ("dropped", None),
        ("completed", 500),
        ("completed", 1000),
    )
    require(
        len(trace["events"]) == len(timing_specs), "smoke trace must have eight events"
    )
    events: list[dict[str, Any]] = []
    for trace_event, (status, latency) in zip(
        trace["events"], timing_specs, strict=True
    ):
        row = copy.deepcopy(
            by_event[contract.event_identity_key(trace_event, "trace timing fixture")]
        )
        row["status"] = status
        if status == "completed":
            require(latency is not None, "completed fixture must carry latency")
            row["completion_ns"] = trace_event["arrival_ns"] + latency
            row["latency_ns"] = latency
            row["deadline_missed"] = latency >= 1000
            row["rejection_reason"] = None
        else:
            row["completion_ns"] = None
            row["latency_ns"] = None
            row["deadline_missed"] = True
            row["rejection_reason"] = f"contract-test-{status}"
        events.append(row)
    evaluator["events"] = list(reversed(events))
    output_path.write_text(json.dumps(evaluator, sort_keys=True, indent=2) + "\n")


def assert_schema_is_closed(
    value: dict[str, Any], schema_path: pathlib.Path, subject: str
) -> None:
    mutated = copy.deepcopy(value)
    mutated["unknown_contract_test_field"] = True
    expect_value_error(
        lambda: contract.validate_schema(mutated, schema_path, subject),
        f"unknown {subject} schema field",
    )


def assert_intervals(metrics: dict[str, Any]) -> None:
    interval_fields = {
        "method",
        "confidence",
        "z",
        "decimal_precision",
        "lower",
        "upper",
    }
    for name, metric in metrics["metrics"].items():
        interval = metric["interval"]
        require(set(interval) == interval_fields, f"{name} interval fields")
        require(
            interval
            == contract.wilson_score_interval(metric["failures"], metric["trials"]),
            f"{name} authoritative interval",
        )
        require(interval["method"] == "wilson-score", f"{name} method")
        require(interval["confidence"] == "0.95", f"{name} confidence")
        require(interval["z"] == "1.959963984540054", f"{name} z")
        require(interval["decimal_precision"] == 80, f"{name} decimal precision")
        if metric["trials"] == 0:
            require(metric["rate"] is None, f"{name} empty rate")
            require(interval["lower"] is None, f"{name} empty lower interval")
            require(interval["upper"] is None, f"{name} empty upper interval")
        else:
            require(
                metric["rate"] == metric["failures"] / metric["trials"],
                f"{name} rate",
            )
            require(
                float(interval["lower"]) <= metric["rate"] <= float(interval["upper"]),
                f"{name} interval coverage",
            )

    expected_endpoints = {
        (1, 2): (
            "0.09453120573423072979332660090049532876811514151649068727915753710879728153327306",
            "0.90546879426576927020667339909950467123188485848350931272084246289120271846672694",
        ),
        (1, 4): (
            "0.04558726080970056642121090355018197371995913737469492717608346582434258305249401",
            "0.69935815741759808443505739137605354951009979595993213754901420635683233743665791",
        ),
        (3, 4): (
            "0.30064184258240191556494260862394645048990020404006786245098579364316766256334209",
            "0.95441273919029943357878909644981802628004086262530507282391653417565741694750599",
        ),
    }
    for counts, endpoints in expected_endpoints.items():
        interval = contract.wilson_score_interval(*counts)
        require(
            (interval["lower"], interval["upper"]) == endpoints,
            f"known Wilson endpoints for {counts}",
        )

    zero = contract.wilson_score_interval(0, 8)
    all_failed = contract.wilson_score_interval(8, 8)
    require(zero["lower"] == "0", "zero-failure Wilson lower endpoint")
    require(all_failed["upper"] == "1", "all-failure Wilson upper endpoint")
    empty = contract.wilson_score_interval(0, 0)
    require(empty["lower"] is None and empty["upper"] is None, "empty interval")
    expect_value_error(
        lambda: contract.wilson_score_interval(2, 1), "invalid Wilson counts"
    )


def exercise_contract(distance: int, bundle: pathlib.Path) -> None:
    schemas = {
        name: bundle / "schema" / filename for name, filename in SCHEMA_FILES.items()
    }
    trace_path = bundle / "trace/manifest.json"
    evaluator_path = bundle / "trace/evaluator-result.json"
    reference_path = bundle / "reference/manifest.json"

    trace, trace_artifacts = contract.load_trace(trace_path, schemas["trace"])
    require(trace["experiment"]["distance"] == distance, "trace distance")
    require(trace["experiment"]["rounds"] == distance, "trace rounds")
    require(len(trace["events"]) == 8, "small trace event count")
    reference = contract.validate_reference(
        trace_path, schemas["trace"], reference_path, schemas["reference"]
    )
    require(reference["decoder"]["version"] == "2.3.1", "PyMatching version")
    require(
        reference["decoder"]["source_sha256"] == contract.PYMATCHING_SOURCE_SHA256,
        "PyMatching source identity",
    )
    require(
        len(reference["predictions"]) == len(trace["events"]),
        "reference prediction coverage",
    )

    with tempfile.TemporaryDirectory() as temporary:
        root = pathlib.Path(temporary)
        reordered_reference_root = root / "reference"
        shutil.copytree(reference_path.parent, reordered_reference_root)
        reordered_reference_root.chmod(0o700)
        reordered_reference_path = reordered_reference_root / "manifest.json"
        reordered_reference_path.chmod(0o600)
        reordered_reference = contract.read_json(
            reordered_reference_path, "reordered reference"
        )
        reordered_reference["predictions"].reverse()
        write_manifest(reordered_reference_path, reordered_reference, "reference_id")
        contract.validate_reference(
            trace_path,
            schemas["trace"],
            reordered_reference_path,
            schemas["reference"],
        )

        mapping, mapping_path = build_mapping(trace, root / "mapping")
        mapping = contract.validate_mapping(trace, mapping_path, schemas["mapping"])

        outcomes_path = root / "outcomes.json"
        outcomes = build_outcomes(
            trace, trace_artifacts, mapping, mapping_path, outcomes_path
        )
        outcomes = contract.validate_outcomes(
            trace, mapping, mapping_path, outcomes_path, schemas["outcomes"]
        )

        evaluator_fixture_path = root / "evaluator-fixture.json"
        build_timing_input(trace, evaluator_path, evaluator_fixture_path)
        timings_path = root / "timings.json"
        contract.timings_from_evaluator(
            trace_path,
            schemas["trace"],
            evaluator_fixture_path,
            schemas["timings"],
            timings_path,
        )
        timings = contract.read_json(timings_path, "timings")
        timings["events"].reverse()
        write_manifest(timings_path, timings, "timings_id")
        timings = contract.validate_timings(trace, timings_path, schemas["timings"])

        metrics_path = root / "metrics.json"
        contract.assess(
            trace_path,
            schemas["trace"],
            reordered_reference_path,
            schemas["reference"],
            mapping_path,
            schemas["mapping"],
            outcomes_path,
            schemas["outcomes"],
            timings_path,
            schemas["timings"],
            schemas["metrics"],
            metrics_path,
        )
        metrics = contract.read_json(metrics_path, "logical metrics")
        contract.validate_schema(metrics, schemas["metrics"], "logical metrics")
        require(
            metrics["evaluation_id"] == contract.identity(metrics, "evaluation_id"),
            "metrics identity",
        )
        require(metrics["counts"]["offered"] == 8, "offered count")
        require(
            metrics["counts"]["decoder_outcomes"]
            == {"decoded": 5, "rejected": 2, "dropped": 1},
            "decoder outcome counts",
        )
        require(metrics["counts"]["intrinsic_evaluated"] == 5, "intrinsic trials")
        expected_metrics = {
            "intrinsic_logical_error": (2, 5),
            "late": (3, 8),
            "rejected": (2, 8),
            "dropped": (2, 8),
            "operational_failure": (7, 8),
        }
        for name, (failures, trials) in expected_metrics.items():
            metric = metrics["metrics"][name]
            require(metric["failures"] == failures, f"{name} failures")
            require(metric["trials"] == trials, f"{name} trials")
        require(
            metrics["failure_accounting"]["sum_of_individual_counts"] == 9,
            "overlap-sensitive sum",
        )
        require(metrics["failure_accounting"]["union_count"] == 7, "set union")
        intersections = metrics["failure_accounting"]["intersections"]
        require(intersections["logical_error_and_late"] == 1, "logical/late overlap")
        require(intersections["rejected_and_dropped"] == 1, "reject/drop overlap")
        require(
            sum(
                row["count"]
                for row in metrics["failure_accounting"]["exclusive_combinations"]
            )
            == 8,
            "exclusive combination partition",
        )
        rows = metrics["events"]
        require(rows[0]["complete_correction_latency_ns"] == 999, "999 ns fixture")
        require(not rows[0]["late"], "completion before 1000 ns must be on time")
        require(rows[1]["complete_correction_latency_ns"] == 1000, "1000 ns fixture")
        require(rows[1]["late"], "completion at 1000 ns must be late")
        require(rows[2]["complete_correction_latency_ns"] == 1001, "1001 ns fixture")
        require(rows[2]["late"], "completion after 1000 ns must be late")
        require(
            [contract.event_identity_key(row, "metric row") for row in rows]
            == [
                contract.event_identity_key(row, "trace row") for row in trace["events"]
            ],
            "joined metrics must retain trace order",
        )
        assert_intervals(metrics)
        non_wilson_metrics = copy.deepcopy(metrics)
        non_wilson_metrics["metrics"]["late"]["interval"]["method"] = (
            "legacy-publication-interval"
        )
        expect_value_error(
            lambda: contract.validate_schema(
                non_wilson_metrics, schemas["metrics"], "non-Wilson logical metrics"
            ),
            "non-Wilson publication interval",
        )

        expected_reference_failures = sum(
            contract.reference_observable_bytes(
                reordered_reference,
                contract.artifact_data(
                    reordered_reference_path.parent,
                    reordered_reference["artifacts"],
                    "reference",
                ),
                contract.join_events(
                    trace["events"],
                    reordered_reference["predictions"],
                    "reference predictions",
                )[contract.event_identity_key(event, "trace reference event")],
            )
            != contract.trace_observable_bytes(trace, trace_artifacts, event)
            for event in trace["events"]
        )
        require(
            metrics["metrics"]["reference_logical_error"]["failures"]
            == expected_reference_failures,
            "reference logical failures",
        )

        assert_schema_is_closed(trace, schemas["trace"], "trace")
        assert_schema_is_closed(reference, schemas["reference"], "reference")
        assert_schema_is_closed(mapping, schemas["mapping"], "mapping")
        assert_schema_is_closed(outcomes, schemas["outcomes"], "outcomes")
        assert_schema_is_closed(timings, schemas["timings"], "timings")
        assert_schema_is_closed(metrics, schemas["metrics"], "metrics")

        duplicate_outcomes = copy.deepcopy(outcomes)
        duplicate_outcomes["outcomes"][0].update(
            contract.expected_event_identity(duplicate_outcomes["outcomes"][1])
        )
        duplicate_outcomes_path = root / "duplicate-outcomes.json"
        write_manifest(duplicate_outcomes_path, duplicate_outcomes, "outcomes_id")
        expect_value_error(
            lambda: contract.validate_outcomes(
                trace,
                mapping,
                mapping_path,
                duplicate_outcomes_path,
                schemas["outcomes"],
            ),
            "duplicate stable outcome identity",
        )

        bad_timing = copy.deepcopy(timings)
        completed = next(
            row for row in bad_timing["events"] if row["status"] == "completed"
        )
        completed["complete_correction_latency_ns"] += 1
        bad_timing_path = root / "bad-timing.json"
        write_manifest(bad_timing_path, bad_timing, "timings_id")
        expect_value_error(
            lambda: contract.validate_timings(
                trace, bad_timing_path, schemas["timings"]
            ),
            "inconsistent complete-correction timing",
        )

        tampered_reference = copy.deepcopy(reordered_reference)
        tampered_reference["predictions"][0]["prediction"]["sha256"] = "0" * 64
        tampered_reference_path = reordered_reference_root / "tampered.json"
        write_manifest(tampered_reference_path, tampered_reference, "reference_id")
        expect_value_error(
            lambda: contract.validate_reference(
                trace_path,
                schemas["trace"],
                tampered_reference_path,
                schemas["reference"],
            ),
            "tampered reference prediction",
        )

        diagnostics = io.StringIO()
        with contextlib.redirect_stderr(diagnostics):
            return_code = contract.main(
                [
                    "validate-reference",
                    "--trace-manifest",
                    str(root / "missing-trace.json"),
                    "--trace-schema",
                    str(schemas["trace"]),
                    "--reference-manifest",
                    str(reference_path),
                    "--reference-schema",
                    str(schemas["reference"]),
                ]
            )
        require(return_code == 1, "invalid CLI input exit status")
        require("Traceback" not in diagnostics.getvalue(), "invalid CLI traceback")


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--distance", type=int, choices=(3, 9), required=True)
    parser.add_argument("--bundle", type=pathlib.Path, required=True)
    return parser.parse_args(list(argv))


def main(argv: Iterable[str] = sys.argv[1:]) -> int:
    args = parse_args(argv)
    exercise_contract(args.distance, args.bundle)
    print(f"STIM_REFERENCE_LER_D{args.distance}_PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
