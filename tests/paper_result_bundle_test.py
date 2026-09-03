#!/usr/bin/env python3
"""Behavioral checks for the immutable paper-result bundle."""

from __future__ import annotations

import argparse
import copy
import csv
import hashlib
import json
import pathlib
import shutil
import subprocess
import sys
import tempfile
from collections.abc import Iterable
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "tools/evaluation"))

import aggregate_paper_results as aggregator  # noqa: E402


EXPECTED_COUNTS = {
    "reference_ler": (1, 4),
    "intrinsic_ler": (1, 2),
    "late_rate": (1, 4),
    "rejection_rate": (1, 4),
    "drop_rate": (1, 4),
    "operational_failure_rate": (3, 4),
}
EXPECTED_INTERVALS = {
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


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def read_json(path: pathlib.Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    require(isinstance(value, dict), f"{path} is not an object")
    return value


def identity(value: dict[str, Any], field: str) -> str:
    body = {key: item for key, item in value.items() if key != field}
    data = json.dumps(
        body, sort_keys=True, separators=(",", ":"), ensure_ascii=True
    ).encode()
    return "sha256:" + hashlib.sha256(data).hexdigest()


def command(
    program: pathlib.Path,
    fixture: pathlib.Path,
    schema_dir: pathlib.Path,
    output: pathlib.Path,
) -> list[str]:
    return [
        str(program),
        "build",
        "--trace-manifest",
        str(fixture / "trace/manifest.json"),
        "--reference-predictions",
        str(fixture / "reference/manifest.json"),
        "--decoder-outcomes",
        str(fixture / "decoder-outcomes.json"),
        "--correction-timings",
        str(fixture / "correction-timings.json"),
        "--build-provenance",
        str(fixture / "build-provenance.json"),
        "--runtime-provenance",
        str(fixture / "runtime-provenance.json"),
        "--schema-dir",
        str(schema_dir),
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


def file_bytes(root: pathlib.Path) -> dict[str, bytes]:
    return {
        path.relative_to(root).as_posix(): path.read_bytes()
        for path in sorted(root.rglob("*"))
        if path.is_file()
    }


def assert_metrics(
    output: pathlib.Path, fixture: pathlib.Path, schema_dir: pathlib.Path
) -> None:
    aggregate = read_json(output / "aggregate.json")
    raw = read_json(output / "raw.json")
    require(aggregate["counts"]["offered"] == 4, "offered count")
    require(aggregate["counts"]["intrinsic_evaluated"] == 2, "intrinsic denominator")
    for name, expected in EXPECTED_COUNTS.items():
        metric = aggregate["metrics"][name]
        require((metric["failures"], metric["trials"]) == expected, f"{name} counts")
        require(metric["rate"]["numerator"] == expected[0], f"{name} exact numerator")
        require(
            metric["rate"]["denominator"] == expected[1], f"{name} exact denominator"
        )
        interval = metric["interval"]
        require(
            set(interval)
            == {
                "method",
                "confidence",
                "z",
                "decimal_precision",
                "lower",
                "upper",
            },
            f"{name} interval fields",
        )
        require(interval["method"] == "wilson-score", f"{name} interval method")
        require(interval["confidence"] == "0.95", f"{name} confidence")
        require(interval["z"] == "1.959963984540054", f"{name} z")
        require(interval["decimal_precision"] == 80, f"{name} decimal precision")
        require(
            (interval["lower"], interval["upper"]) == EXPECTED_INTERVALS[expected],
            f"{name} exact interval",
        )

    non_wilson = copy.deepcopy(aggregate["metrics"])
    non_wilson["late_rate"]["interval"]["method"] = "legacy-publication-interval"
    try:
        aggregator.validate_publication_intervals(non_wilson)
    except ValueError:
        pass
    else:
        raise AssertionError("non-Wilson bundle interval was accepted")

    accounting = aggregate["failure_accounting"]
    require(accounting["operation"] == "set-union", "set-union declaration")
    require(accounting["union_count"] == 3, "overlap-aware union count")
    require(accounting["overlapping_event_count"] == 1, "overlap count")
    require(
        accounting["intersections"]["logical_error_and_late"] == 1,
        "logical/late intersection",
    )
    individual_count_sum = sum(
        aggregate["metrics"][name]["failures"]
        for name in ("intrinsic_ler", "late_rate", "rejection_rate", "drop_rate")
    )
    require(individual_count_sum == 4, "fixture must distinguish addition from union")
    require(
        accounting["union_count"] != individual_count_sum, "probabilities were added"
    )

    events = raw["events"]
    require(len(events) == 4, "raw event count")
    require(events[1]["logical_error"] and events[1]["late"], "overlap flags")
    require(
        events[1]["complete_correction_ns"] == events[1]["deadline_ns"],
        "deadline equality fixture",
    )
    require(events[1]["operational_failure"], "overlap union")
    require(not events[0]["operational_failure"], "successful event")

    with (output / "aggregate.csv").open(encoding="utf-8", newline="") as handle:
        csv_rows = {row["metric"]: row for row in csv.DictReader(handle)}
    require(set(csv_rows) == set(EXPECTED_COUNTS), "aggregate CSV metrics")
    require(
        csv_rows["operational_failure_rate"]["failures"] == "3", "aggregate CSV union"
    )
    require(
        csv_rows["intrinsic_ler"]["trials"] == "2", "aggregate CSV intrinsic trials"
    )

    manifest = read_json(output / "manifest.json")
    require(manifest["bundle_id"] == identity(manifest, "bundle_id"), "bundle identity")
    require(
        manifest["aggregator"]["publication_statistics_sha256"]
        == hashlib.sha256(
            (ROOT / "tools/evaluation/publication_statistics.py").read_bytes()
        ).hexdigest(),
        "publication-statistics source identity",
    )
    require(
        (output / "inputs/build-provenance.json").read_bytes()
        == (fixture / "build-provenance.json").read_bytes(),
        "build provenance changed",
    )
    require(
        (output / "inputs/runtime-provenance.json").read_bytes()
        == (fixture / "runtime-provenance.json").read_bytes(),
        "runtime provenance changed",
    )
    for schema_name in (
        "evaluation-trace-manifest.schema.json",
        "evaluation-reference-predictions.schema.json",
        "evaluation-decoder-outcomes.schema.json",
        "evaluation-correction-timings.schema.json",
    ):
        require(
            (output / "schemas" / schema_name).read_bytes()
            == (schema_dir / schema_name).read_bytes(),
            f"schema changed: {schema_name}",
        )
    require((output / "SHA256SUMS").is_file(), "checksum inventory")


def copy_fixture(source: pathlib.Path, destination: pathlib.Path) -> None:
    shutil.copytree(source, destination, copy_function=shutil.copyfile)


def rewrite_identity(path: pathlib.Path, field: str) -> dict[str, Any]:
    value = read_json(path)
    value[field] = identity(value, field)
    path.write_text(
        json.dumps(value, sort_keys=True, indent=2) + "\n", encoding="utf-8"
    )
    return value


def assert_rejections(
    program: pathlib.Path,
    fixture: pathlib.Path,
    schema_dir: pathlib.Path,
    temporary: pathlib.Path,
) -> None:
    bad_trace = temporary / "bad-trace"
    copy_fixture(fixture, bad_trace)
    outcomes_path = bad_trace / "decoder-outcomes.json"
    outcomes = read_json(outcomes_path)
    outcomes["trace_id"] = "sha256:" + "f" * 64
    outcomes_path.write_text(
        json.dumps(outcomes, sort_keys=True, indent=2) + "\n", encoding="utf-8"
    )
    rewrite_identity(outcomes_path, "outcomes_id")
    destination = temporary / "bad-trace-output"
    failure = run(
        command(program, bad_trace, schema_dir, destination), expect_success=False
    )
    require("different trace" in failure.stderr, "cross-trace diagnostic")
    require(not destination.exists(), "failed build left a partial bundle")

    duplicate = temporary / "duplicate"
    copy_fixture(fixture, duplicate)
    outcomes_path = duplicate / "decoder-outcomes.json"
    outcomes = read_json(outcomes_path)
    outcomes["outcomes"][-1] = dict(outcomes["outcomes"][0])
    outcomes["outcomes_id"] = identity(outcomes, "outcomes_id")
    outcomes_path.write_text(
        json.dumps(outcomes, sort_keys=True, indent=2) + "\n", encoding="utf-8"
    )
    destination = temporary / "duplicate-output"
    failure = run(
        command(program, duplicate, schema_dir, destination), expect_success=False
    )
    require(
        "duplicate stable event identity" in failure.stderr,
        "duplicate event diagnostic",
    )

    bad_artifact = temporary / "bad-artifact"
    copy_fixture(fixture, bad_artifact)
    (bad_artifact / "trace/artifacts/a.observables.b8").write_bytes(b"\x00\x00")
    destination = temporary / "bad-artifact-output"
    failure = run(
        command(program, bad_artifact, schema_dir, destination), expect_success=False
    )
    require(
        "artifact checksum differs" in failure.stderr, "artifact checksum diagnostic"
    )

    bad_provenance = temporary / "bad-provenance"
    copy_fixture(fixture, bad_provenance)
    (bad_provenance / "runtime-provenance.json").write_text(
        '{"run_id":"unversioned"}\n', encoding="utf-8"
    )
    destination = temporary / "bad-provenance-output"
    failure = run(
        command(program, bad_provenance, schema_dir, destination), expect_success=False
    )
    require("schema or version marker" in failure.stderr, "provenance diagnostic")


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--program", required=True, type=pathlib.Path)
    parser.add_argument("--fixture", required=True, type=pathlib.Path)
    parser.add_argument("--schema-dir", required=True, type=pathlib.Path)
    parser.add_argument("--output", required=True, type=pathlib.Path)
    return parser.parse_args(list(argv))


def main(argv: Iterable[str] | None = None) -> int:
    args = parse_args([] if argv is None else argv)
    with tempfile.TemporaryDirectory(
        prefix="qshell-paper-result-test-"
    ) as temporary_text:
        temporary = pathlib.Path(temporary_text)
        first = temporary / "first"
        second = temporary / "second"
        run(command(args.program, args.fixture, args.schema_dir, first))
        run(command(args.program, args.fixture, args.schema_dir, second))
        run([str(args.program), "validate", "--bundle", str(first)])
        require(
            file_bytes(first) == file_bytes(second),
            "bundle bytes are not deterministic",
        )
        assert_metrics(first, args.fixture, args.schema_dir)

        tampered = temporary / "tampered"
        shutil.copytree(first, tampered)
        with (tampered / "raw.csv").open("a", encoding="utf-8") as handle:
            handle.write("tampered\n")
        failure = run(
            [str(args.program), "validate", "--bundle", str(tampered)],
            expect_success=False,
        )
        require("checksum mismatch" in failure.stderr, "tampered bundle diagnostic")

        occupied = temporary / "occupied"
        occupied.mkdir()
        (occupied / "keep").write_text("preserve\n", encoding="utf-8")
        failure = run(
            command(args.program, args.fixture, args.schema_dir, occupied),
            expect_success=False,
        )
        require(
            "must not exist or must be an empty directory" in failure.stderr,
            "immutable output diagnostic",
        )
        require(
            (occupied / "keep").read_text(encoding="utf-8") == "preserve\n",
            "occupied output changed",
        )

        assert_rejections(args.program, args.fixture, args.schema_dir, temporary)
        shutil.copytree(first, args.output)
    return 0


if __name__ == "__main__":
    import sys

    raise SystemExit(main(sys.argv[1:]))
