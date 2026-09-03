#!/usr/bin/env python3
"""Plan and resume hash-bound QShell evaluation shards."""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import os
import pathlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from collections.abc import Iterable, Mapping
from typing import Any

RUNNER_NAME = "qshell-evaluation-shard-runner"
SCHEDULE_FORMAT = 1
PLAN_FORMAT = 1
FORMAT = 2
PROVIDER_PROTOCOL = "qshell-evaluation-provider/v2"
SCHEDULE_SCHEMA = "qshell-frozen-evaluation-shard-schedules"
SCHEDULE_SHA256 = "0e8dd18251e78f51690207ce146589da93786731e7b396f1dcf65b7545a20155"
PLAN_SCHEMA_ID = "https://tum-dse.github.io/qshell/schemas/evaluation-run-plan-1.json"
PLAN_SCHEMA = "qshell-evaluation-run-plan"
REQUEST_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-shard-request-2.json"
)
REQUEST_SCHEMA = "qshell-evaluation-shard-request"
RUN_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-run-manifest-2.json"
)
RUN_SCHEMA = "qshell-evaluation-run-manifest"
SHARD_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-shard-manifest-2.json"
)
SHARD_SCHEMA = "qshell-evaluation-shard-manifest"
PROVIDER_MANIFEST_SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-provider-manifest-2.json"
)
PROVIDER_MANIFEST_SCHEMA = "qshell-evaluation-provider-manifest"
STREAM_ENCODING = "application/x-ndjson"
INTEGRITY_CHUNK_BYTES = 1024 * 1024
MAXIMUM_RECORD_BYTES = 1024 * 1024
MAXIMUM_CONCURRENCY = 32
RELATIVE_PATH_PATTERN = re.compile(
    r"[a-zA-Z0-9][a-zA-Z0-9._-]*(?:/[a-zA-Z0-9][a-zA-Z0-9._-]*)*"
)
IDENTIFIER_PATTERN = re.compile(r"[a-z0-9][a-z0-9._-]*")
RECORD_KINDS = {
    "stim": "stim-events",
    "reference": "reference-predictions",
    "decoder-results": "decoder-outcomes",
}
REQUIRED_INPUTS = ("stim", "reference", "decoder-results")
THROUGH_STAGES = ("stim", "reference", "decoder")
THROUGH_INPUT = {
    "stim": "stim",
    "reference": "reference",
    "decoder": "decoder-results",
}
STAGE_STATUS = {
    "stim": "stim-complete",
    "reference": "reference-complete",
    "decoder-results": "complete",
}
STATUS_INPUT_COUNT = {
    "pending": 0,
    "stim-complete": 1,
    "reference-complete": 2,
    "complete": 3,
}
NO_TIMING_POLICY = (
    "hardware-completion-timing-must-be-supplied-and-joined-by-a-separate-"
    "measurement-contract"
)
UINT64_MAX = (1 << 64) - 1


class RunnerError(RuntimeError):
    """A user-visible evaluation runner contract failure."""


def canonical_bytes(value: Any) -> bytes:
    return json.dumps(
        value, sort_keys=True, separators=(",", ":"), ensure_ascii=True
    ).encode("utf-8")


def formatted_bytes(value: Any) -> bytes:
    return (
        json.dumps(value, sort_keys=True, indent=2, ensure_ascii=True) + "\n"
    ).encode("utf-8")


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def sha256_file(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        while chunk := source.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def with_identity(value: dict[str, Any], field: str) -> dict[str, Any]:
    result = dict(value)
    result[field] = "pending"
    content = {key: item for key, item in result.items() if key != field}
    result[field] = "sha256:" + sha256_bytes(canonical_bytes(content))
    return result


def validate_identity(value: Mapping[str, Any], field: str, subject: str) -> None:
    actual = value.get(field)
    content = {key: item for key, item in value.items() if key != field}
    expected = "sha256:" + sha256_bytes(canonical_bytes(content))
    if actual != expected:
        raise RunnerError(f"{subject} {field} does not match its canonical content")


def read_json(path: pathlib.Path, subject: str) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise RunnerError(f"failed to read {subject} {path}: {error}") from error
    if not isinstance(value, dict):
        raise RunnerError(f"{subject} must be a JSON object")
    return value


def atomic_write(path: pathlib.Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = formatted_bytes(value)
    temporary = path.with_name(f".{path.name}.tmp-{os.getpid()}")
    try:
        with temporary.open("wb") as output:
            output.write(data)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
    finally:
        try:
            temporary.unlink()
        except FileNotFoundError:
            pass


def require_keys(value: Any, expected: set[str], subject: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise RunnerError(f"{subject} must be an object")
    actual = set(value)
    if actual != expected:
        raise RunnerError(
            f"{subject} fields differ "
            f"(missing={sorted(expected - actual)}, unknown={sorted(actual - expected)})"
        )
    return value


def require_uint(value: Any, subject: str, minimum: int = 0) -> int:
    if (
        isinstance(value, bool)
        or not isinstance(value, int)
        or value < minimum
        or value > UINT64_MAX
    ):
        raise RunnerError(f"{subject} must be an unsigned 64-bit integer >= {minimum}")
    return value


def parse_seed(value: Any, subject: str) -> int:
    if (
        not isinstance(value, str)
        or len(value) != 18
        or not value.startswith("0x")
        or value.lower() != value
    ):
        raise RunnerError(f"{subject} must be a lowercase, 16-digit hexadecimal seed")
    try:
        seed = int(value[2:], 16)
    except ValueError as error:
        raise RunnerError(f"{subject} is not hexadecimal") from error
    if seed > UINT64_MAX:
        raise RunnerError(f"{subject} exceeds uint64")
    return seed


def seed_hex(seed: int) -> str:
    return f"0x{seed:016x}"


def default_schedule_path() -> pathlib.Path:
    configured = os.environ.get("QSHELL_EVALUATION_SCHEDULE")
    if configured:
        return pathlib.Path(configured)
    return (
        pathlib.Path(__file__).resolve().parents[2]
        / "contracts"
        / ("evaluation-shard-schedules.json")
    )


def validate_schedule(schedule: dict[str, Any], path: pathlib.Path) -> None:
    require_keys(
        schedule,
        {"$schema", "schema", "format", "workload_contract", "campaigns"},
        "schedule contract",
    )
    if schedule["schema"] != SCHEDULE_SCHEMA or schedule["format"] != SCHEDULE_FORMAT:
        raise RunnerError("unsupported schedule contract schema or format")
    workload = require_keys(
        schedule["workload_contract"],
        {
            "circuit_family",
            "basis",
            "distances",
            "rounds",
            "noise",
            "work_unit",
            "deadline_ns",
            "late_rule",
        },
        "schedule workload contract",
    )
    expected_workload = {
        "circuit_family": "surface_code:rotated_memory_z",
        "basis": "z",
        "distances": [3, 9],
        "rounds": "distance",
        "noise": {
            "after_clifford_depolarization": 0.001,
            "before_round_data_depolarization": 0.001,
            "before_measure_flip_probability": 0.001,
            "after_reset_flip_probability": 0.001,
        },
        "work_unit": "one-stim-shot",
        "deadline_ns": 1000,
        "late_rule": "completion-at-or-after-deadline-is-late",
    }
    if workload != expected_workload:
        raise RunnerError(
            "schedule workload differs from the frozen evaluation contract"
        )

    campaigns = require_keys(schedule["campaigns"], {"replay", "ler"}, "campaigns")
    intervals: list[tuple[int, int, str]] = []
    for campaign_name, campaign_value in campaigns.items():
        campaign = require_keys(
            campaign_value,
            {"purpose", "base", "extension", "smoke"},
            f"campaigns.{campaign_name}",
        )
        if not isinstance(campaign["purpose"], str) or not campaign["purpose"]:
            raise RunnerError(f"campaigns.{campaign_name}.purpose must be nonempty")
        for range_name in ("base", "extension", "smoke"):
            count_field = "maximum_shards" if range_name == "extension" else "shards"
            seed_range = require_keys(
                campaign[range_name],
                {count_field, "shots_per_shard", "seed_first", "seed_last"},
                f"campaigns.{campaign_name}.{range_name}",
            )
            count = require_uint(
                seed_range[count_field],
                f"campaigns.{campaign_name}.{range_name}.{count_field}",
                1,
            )
            require_uint(
                seed_range["shots_per_shard"],
                f"campaigns.{campaign_name}.{range_name}.shots_per_shard",
                1,
            )
            first = parse_seed(
                seed_range["seed_first"],
                f"campaigns.{campaign_name}.{range_name}.seed_first",
            )
            last = parse_seed(
                seed_range["seed_last"],
                f"campaigns.{campaign_name}.{range_name}.seed_last",
            )
            if last - first + 1 != count:
                raise RunnerError(
                    f"campaigns.{campaign_name}.{range_name} seed capacity differs"
                )
            intervals.append((first, last, f"{campaign_name}.{range_name}"))
        if (
            campaign["base"]["shots_per_shard"]
            != campaign["extension"]["shots_per_shard"]
        ):
            raise RunnerError(
                f"campaigns.{campaign_name} base and extension shard sizes differ"
            )

    intervals.sort()
    for previous, current in zip(intervals, intervals[1:], strict=False):
        if current[0] <= previous[1]:
            raise RunnerError(f"seed ranges overlap: {previous[2]} and {current[2]}")

    expected_schedule_sha256 = sha256_file(path)
    if expected_schedule_sha256 != SCHEDULE_SHA256:
        raise RunnerError(
            "schedule contract byte hash differs from the frozen runner hash "
            f"(expected {SCHEDULE_SHA256}, got {expected_schedule_sha256})"
        )


def load_schedule(path: pathlib.Path) -> dict[str, Any]:
    schedule = read_json(path, "schedule contract")
    validate_schedule(schedule, path)
    return schedule


def range_descriptor(value: dict[str, Any], count_field: str) -> dict[str, Any]:
    first = parse_seed(value["seed_first"], "seed range first")
    last = parse_seed(value["seed_last"], "seed range last")
    return {
        "seed_first": first,
        "seed_last": last,
        "seed_first_hex": seed_hex(first),
        "seed_last_hex": seed_hex(last),
        "capacity": value[count_field],
    }


def build_plan(
    schedule: dict[str, Any],
    campaign_name: str,
    distance: int,
    smoke: bool,
    extension_shards: int,
) -> dict[str, Any]:
    if campaign_name not in ("replay", "ler"):
        raise RunnerError("campaign must be replay or ler")
    if distance not in (3, 9):
        raise RunnerError("distance must be 3 or 9")
    extension_shards = require_uint(extension_shards, "extension shards")
    campaign = schedule["campaigns"][campaign_name]
    if smoke and extension_shards:
        raise RunnerError("smoke mode cannot schedule publication extension shards")
    if extension_shards > campaign["extension"]["maximum_shards"]:
        raise RunnerError(
            f"extension shard count exceeds the reserved {campaign_name} range"
        )

    ranges = {
        "base": range_descriptor(campaign["base"], "shards"),
        "extension": range_descriptor(campaign["extension"], "maximum_shards"),
        "smoke": range_descriptor(campaign["smoke"], "shards"),
    }
    shards: list[dict[str, Any]] = []
    if smoke:
        shots_per_shard = campaign["smoke"]["shots_per_shard"]
        base_shards = 0
        smoke_shards = campaign["smoke"]["shards"]
        selections = (("smoke", smoke_shards),)
    else:
        shots_per_shard = campaign["base"]["shots_per_shard"]
        base_shards = campaign["base"]["shards"]
        smoke_shards = 0
        selections = (("base", base_shards), ("extension", extension_shards))
    for kind, count in selections:
        first = ranges[kind]["seed_first"]
        for index in range(count):
            seed = first + index
            shards.append(
                {
                    "shard_id": f"{campaign_name}-{kind}-{index:04d}",
                    "kind": kind,
                    "index": index,
                    "seed": seed,
                    "seed_hex": seed_hex(seed),
                    "shots": shots_per_shard,
                }
            )

    workload = schedule["workload_contract"]
    experiment = {
        "circuit_family": workload["circuit_family"],
        "basis": workload["basis"],
        "distance": distance,
        "rounds": distance,
        "noise": workload["noise"],
        "work_unit": workload["work_unit"],
        "deadline_ns": workload["deadline_ns"],
        "late_rule": workload["late_rule"],
    }
    plan = {
        "$schema": PLAN_SCHEMA_ID,
        "schema": PLAN_SCHEMA,
        "format": PLAN_FORMAT,
        "plan_id": "pending",
        "runner": {"name": RUNNER_NAME, "format": PLAN_FORMAT},
        "schedule": {
            "schema": SCHEDULE_SCHEMA,
            "format": SCHEDULE_FORMAT,
            "sha256": SCHEDULE_SHA256,
        },
        "mode": "smoke" if smoke else "publication",
        "campaign": campaign_name,
        "experiment": experiment,
        "sampling": {
            "purpose": campaign["purpose"],
            "base_shards": base_shards,
            "extension_shards": extension_shards,
            "smoke_shards": smoke_shards,
            "total_shards": len(shards),
            "shots_per_shard": shots_per_shard,
            "total_shots": len(shards) * shots_per_shard,
            "seed_ranges": ranges,
            "shards": shards,
        },
        "required_inputs": list(REQUIRED_INPUTS),
        "hardware_timing": {
            "produced_by_runner": False,
            "accepted_as_input": False,
            "policy": NO_TIMING_POLICY,
        },
    }
    return with_identity(plan, "plan_id")


def validate_plan(plan: dict[str, Any], schedule: dict[str, Any]) -> None:
    require_keys(
        plan,
        {
            "$schema",
            "schema",
            "format",
            "plan_id",
            "runner",
            "schedule",
            "mode",
            "campaign",
            "experiment",
            "sampling",
            "required_inputs",
            "hardware_timing",
        },
        "run plan",
    )
    if (
        plan["$schema"] != PLAN_SCHEMA_ID
        or plan["schema"] != PLAN_SCHEMA
        or plan["format"] != PLAN_FORMAT
    ):
        raise RunnerError("unsupported run plan schema or format")
    validate_identity(plan, "plan_id", "run plan")
    sampling = require_keys(
        plan["sampling"],
        {
            "purpose",
            "base_shards",
            "extension_shards",
            "smoke_shards",
            "total_shards",
            "shots_per_shard",
            "total_shots",
            "seed_ranges",
            "shards",
        },
        "run plan sampling",
    )
    mode = plan.get("mode")
    if mode not in ("publication", "smoke"):
        raise RunnerError("run plan mode is unsupported")
    extension_shards = require_uint(
        sampling["extension_shards"], "run plan extension shards"
    )
    expected = build_plan(
        schedule,
        plan.get("campaign"),
        plan.get("experiment", {}).get("distance"),
        mode == "smoke",
        extension_shards,
    )
    if plan != expected:
        raise RunnerError("run plan differs from the frozen schedule expansion")


def provider_descriptor(path: pathlib.Path, subject: str) -> dict[str, Any]:
    try:
        resolved = path.resolve(strict=True)
        metadata = resolved.stat()
    except OSError as error:
        raise RunnerError(
            f"failed to inspect {subject} provider {path}: {error}"
        ) from error
    if not stat.S_ISREG(metadata.st_mode):
        raise RunnerError(f"{subject} provider must resolve to a regular file")
    if not os.access(resolved, os.X_OK):
        raise RunnerError(f"{subject} provider is not executable: {path}")
    return {
        "name": path.name,
        "bytes": metadata.st_size,
        "sha256": sha256_file(resolved),
        "protocol": PROVIDER_PROTOCOL,
    }


def execution_contract(maximum_concurrency: int) -> dict[str, Any]:
    return {
        "provider_protocol": PROVIDER_PROTOCOL,
        "stream_encoding": STREAM_ENCODING,
        "atomic_stage_commits": True,
        "resume_granularity": "provider-stage",
        "maximum_concurrency": maximum_concurrency,
        "inline_event_arrays": False,
    }


def run_identity_content(
    plan_id: str,
    plan_sha256: str,
    providers: dict[str, dict[str, Any]],
    maximum_concurrency: int,
) -> dict[str, Any]:
    return {
        "runner": {"name": RUNNER_NAME, "format": FORMAT},
        "plan": {"plan_id": plan_id, "sha256": plan_sha256},
        "providers": providers,
        "execution": execution_contract(maximum_concurrency),
        "required_inputs": list(REQUIRED_INPUTS),
        "hardware_timing": {
            "produced_by_runner": False,
            "accepted_as_input": False,
            "manifest": None,
        },
    }


def run_id_for(
    plan_id: str,
    plan_sha256: str,
    providers: dict[str, dict[str, Any]],
    maximum_concurrency: int,
) -> str:
    return "sha256:" + sha256_bytes(
        canonical_bytes(
            run_identity_content(plan_id, plan_sha256, providers, maximum_concurrency)
        )
    )


def build_request(
    plan: dict[str, Any], plan_sha256: str, shard: dict[str, Any]
) -> dict[str, Any]:
    request = {
        "$schema": REQUEST_SCHEMA_ID,
        "schema": REQUEST_SCHEMA,
        "format": FORMAT,
        "request_id": "pending",
        "provider_protocol": PROVIDER_PROTOCOL,
        "plan": {"plan_id": plan["plan_id"], "sha256": plan_sha256},
        "mode": plan["mode"],
        "campaign": plan["campaign"],
        "experiment": plan["experiment"],
        "shard": shard,
        "required_outputs": list(REQUIRED_INPUTS),
        "stream_contract": {
            "encoding": STREAM_ENCODING,
            "record_count": shard["shots"],
            "maximum_record_bytes": MAXIMUM_RECORD_BYTES,
            "integrity_chunk_bytes": INTEGRITY_CHUNK_BYTES,
            "inline_event_arrays": False,
        },
        "hardware_timing": {"requested": False},
    }
    return with_identity(request, "request_id")


def initial_shard_manifest(
    run_id: str,
    plan: dict[str, Any],
    plan_sha256: str,
    request: dict[str, Any],
    request_path: str,
    request_sha256: str,
) -> dict[str, Any]:
    manifest = {
        "$schema": SHARD_SCHEMA_ID,
        "schema": SHARD_SCHEMA,
        "format": FORMAT,
        "manifest_id": "pending",
        "run_id": run_id,
        "plan": {"plan_id": plan["plan_id"], "sha256": plan_sha256},
        "request": {
            "request_id": request["request_id"],
            "path": request_path,
            "sha256": request_sha256,
        },
        "shard": request["shard"],
        "status": "pending",
        "inputs": {name: None for name in REQUIRED_INPUTS},
        "hardware_timing": {"status": "not-produced", "manifest": None},
    }
    return with_identity(manifest, "manifest_id")


def normalized_relative_path(path: pathlib.Path, subject: str) -> str:
    value = path.as_posix()
    if (
        path.is_absolute()
        or not path.parts
        or any(part in ("", ".", "..") for part in path.parts)
    ):
        raise RunnerError(f"{subject} is not a normalized relative path")
    return value


def describe_tree(path: pathlib.Path, subject: str) -> dict[str, Any]:
    if path.is_symlink() or not path.is_dir():
        raise RunnerError(f"{subject} output must be a real directory")
    files: list[dict[str, Any]] = []
    try:
        entries = sorted(
            path.rglob("*"), key=lambda item: item.relative_to(path).as_posix()
        )
    except OSError as error:
        raise RunnerError(f"failed to enumerate {subject} output: {error}") from error
    for entry in entries:
        relative = entry.relative_to(path)
        relative_text = normalized_relative_path(relative, f"{subject} artifact path")
        if entry.is_symlink():
            raise RunnerError(
                f"{subject} output contains a symbolic link: {relative_text}"
            )
        if entry.is_dir():
            continue
        if not entry.is_file():
            raise RunnerError(
                f"{subject} output contains a non-regular file: {relative_text}"
            )
        try:
            size = entry.stat().st_size
        except OSError as error:
            raise RunnerError(
                f"failed to inspect {subject} artifact: {error}"
            ) from error
        files.append(
            {"path": relative_text, "bytes": size, "sha256": sha256_file(entry)}
        )
    if not files:
        raise RunnerError(f"{subject} output is empty")
    by_path = {item["path"]: item for item in files}
    if "manifest.json" not in by_path:
        raise RunnerError(f"{subject} output has no manifest.json")
    return {
        "manifest": by_path["manifest.json"],
        "tree_sha256": sha256_bytes(canonical_bytes(files)),
        "files": files,
    }


def output_file(
    root: pathlib.Path, relative_text: Any, subject: str
) -> tuple[str, pathlib.Path]:
    if not isinstance(relative_text, str):
        raise RunnerError(f"{subject} path must be a string")
    relative = pathlib.PurePosixPath(relative_text)
    normalized = normalized_relative_path(
        pathlib.Path(*relative.parts), f"{subject} path"
    )
    if (
        normalized != relative_text
        or RELATIVE_PATH_PATTERN.fullmatch(relative_text) is None
    ):
        raise RunnerError(f"{subject} path is not canonical")
    path = root.joinpath(*relative.parts)
    if path.is_symlink() or not path.is_file():
        raise RunnerError(f"{subject} is missing or is not a regular file")
    return relative_text, path


def expected_provider_upstream(
    shard_root: pathlib.Path, manifest: dict[str, Any], stage: str
) -> list[dict[str, Any]]:
    count = REQUIRED_INPUTS.index(stage)
    result: list[dict[str, Any]] = []
    for upstream_stage in REQUIRED_INPUTS[:count]:
        descriptor = manifest["inputs"].get(upstream_stage)
        if not isinstance(descriptor, dict):
            raise RunnerError(
                f"{stage} provider is missing completed {upstream_stage} input"
            )
        upstream_path = shard_root / upstream_stage / "manifest.json"
        upstream = read_json(upstream_path, f"{upstream_stage} provider manifest")
        result.append(
            {
                "stage": upstream_stage,
                "manifest_id": upstream.get("manifest_id"),
                "manifest_sha256": descriptor["manifest"]["sha256"],
            }
        )
    return result


def stream_chunks(path: pathlib.Path) -> tuple[str, int, list[dict[str, Any]]]:
    whole = hashlib.sha256()
    chunks: list[dict[str, Any]] = []
    offset = 0
    try:
        with path.open("rb") as stream:
            while data := stream.read(INTEGRITY_CHUNK_BYTES):
                whole.update(data)
                chunks.append(
                    {
                        "index": len(chunks),
                        "byte_offset": offset,
                        "bytes": len(data),
                        "sha256": sha256_bytes(data),
                    }
                )
                offset += len(data)
    except OSError as error:
        raise RunnerError(f"failed to hash provider stream {path}: {error}") from error
    if not chunks:
        raise RunnerError("provider record stream is empty")
    return whole.hexdigest(), offset, chunks


def validate_jsonl_records(path: pathlib.Path, expected_count: int) -> None:
    count = 0
    try:
        with path.open("rb") as stream:
            while True:
                line = stream.readline(MAXIMUM_RECORD_BYTES + 1)
                if not line:
                    break
                if len(line) > MAXIMUM_RECORD_BYTES:
                    raise RunnerError(
                        "provider JSONL record exceeds the request byte bound"
                    )
                if not line.endswith(b"\n"):
                    raise RunnerError(
                        "provider JSONL stream has an unterminated record"
                    )
                try:
                    value = json.loads(line)
                except (UnicodeError, json.JSONDecodeError) as error:
                    raise RunnerError(
                        f"provider JSONL record {count} is invalid: {error}"
                    ) from error
                if not isinstance(value, dict):
                    raise RunnerError(
                        f"provider JSONL record {count} must be an object"
                    )
                count += 1
    except OSError as error:
        raise RunnerError(f"failed to read provider stream {path}: {error}") from error
    if count != expected_count:
        raise RunnerError(
            "provider JSONL record count differs from the shard request "
            f"(expected {expected_count}, got {count})"
        )


def validate_provider_output(
    output_root: pathlib.Path,
    stage: str,
    request_path: pathlib.Path,
    request: dict[str, Any],
    shard_manifest: dict[str, Any],
) -> dict[str, Any]:
    tree = describe_tree(output_root, stage)
    provider_path = output_root / "manifest.json"
    provider = read_json(provider_path, f"{stage} provider manifest")
    require_keys(
        provider,
        {
            "$schema",
            "schema",
            "format",
            "manifest_id",
            "protocol",
            "stage",
            "request",
            "shard",
            "upstream",
            "streams",
            "artifacts",
            "hardware_timing",
        },
        f"{stage} provider manifest",
    )
    if (
        provider["$schema"] != PROVIDER_MANIFEST_SCHEMA_ID
        or provider["schema"] != PROVIDER_MANIFEST_SCHEMA
        or provider["format"] != FORMAT
        or provider["protocol"] != PROVIDER_PROTOCOL
        or provider["stage"] != stage
    ):
        raise RunnerError(f"{stage} provider manifest schema or protocol differs")
    validate_identity(provider, "manifest_id", f"{stage} provider manifest")
    expected_request = {
        "request_id": request["request_id"],
        "sha256": sha256_file(request_path),
    }
    if provider["request"] != expected_request:
        raise RunnerError(f"{stage} provider request binding differs")
    if provider["shard"] != request["shard"]:
        raise RunnerError(f"{stage} provider shard binding differs")
    if provider["upstream"] != expected_provider_upstream(
        output_root.parent, shard_manifest, stage
    ):
        raise RunnerError(f"{stage} provider upstream bindings differ")
    if provider["hardware_timing"] != {"included": False}:
        raise RunnerError(f"{stage} provider must not include hardware timing")

    streams = provider["streams"]
    if not isinstance(streams, list) or len(streams) != 1:
        raise RunnerError(f"{stage} provider must declare exactly one record stream")
    stream = require_keys(
        streams[0],
        {
            "name",
            "record_kind",
            "encoding",
            "path",
            "record_count",
            "bytes",
            "sha256",
            "integrity_chunk_bytes",
            "chunks",
        },
        f"{stage} provider stream",
    )
    if (
        stream["name"] != "records"
        or stream["record_kind"] != RECORD_KINDS[stage]
        or stream["encoding"] != STREAM_ENCODING
        or stream["record_count"] != request["shard"]["shots"]
        or stream["integrity_chunk_bytes"] != INTEGRITY_CHUNK_BYTES
    ):
        raise RunnerError(f"{stage} provider stream contract differs from the request")
    stream_relative, stream_path = output_file(
        output_root, stream["path"], f"{stage} provider stream"
    )
    stream_sha256, stream_bytes, chunks = stream_chunks(stream_path)
    if (
        stream["bytes"] != stream_bytes
        or stream["sha256"] != stream_sha256
        or stream["chunks"] != chunks
    ):
        raise RunnerError(f"{stage} provider stream hashes or chunks differ")
    validate_jsonl_records(stream_path, request["shard"]["shots"])

    artifacts = provider["artifacts"]
    if not isinstance(artifacts, list):
        raise RunnerError(f"{stage} provider artifacts must be an array")
    declared_paths = {"manifest.json", stream_relative}
    artifact_names: set[str] = set()
    for index, raw_artifact in enumerate(artifacts):
        artifact = require_keys(
            raw_artifact,
            {"name", "media_type", "path", "bytes", "sha256"},
            f"{stage} provider artifact {index}",
        )
        if (
            not isinstance(artifact["name"], str)
            or IDENTIFIER_PATTERN.fullmatch(artifact["name"]) is None
            or artifact["name"] in artifact_names
            or not isinstance(artifact["media_type"], str)
            or not artifact["media_type"]
        ):
            raise RunnerError(f"{stage} provider artifact identity is invalid")
        artifact_names.add(artifact["name"])
        relative, path = output_file(
            output_root, artifact["path"], f"{stage} provider artifact {index}"
        )
        if relative in declared_paths:
            raise RunnerError(f"{stage} provider declares a duplicate artifact path")
        declared_paths.add(relative)
        try:
            size = path.stat().st_size
        except OSError as error:
            raise RunnerError(
                f"failed to inspect {stage} provider artifact: {error}"
            ) from error
        if artifact["bytes"] != size or artifact["sha256"] != sha256_file(path):
            raise RunnerError(f"{stage} provider artifact hash differs")

    actual_paths = {item["path"] for item in tree["files"]}
    if actual_paths != declared_paths:
        raise RunnerError(
            f"{stage} provider output inventory differs from its manifest"
        )
    tree["provider_manifest"] = {
        "manifest_id": provider["manifest_id"],
        "protocol": provider["protocol"],
        "stage": stage,
        "record_kind": stream["record_kind"],
        "record_count": stream["record_count"],
        "stream_sha256": stream["sha256"],
    }
    return tree


def expected_dependencies(manifest: dict[str, Any], stage: str) -> dict[str, str]:
    dependencies = {"request": manifest["request"]["sha256"]}
    if stage in ("reference", "decoder-results"):
        dependencies["stim"] = manifest["inputs"]["stim"]["tree_sha256"]
    if stage == "decoder-results":
        dependencies["reference"] = manifest["inputs"]["reference"]["tree_sha256"]
    return dependencies


def validate_input_descriptor(
    workspace: pathlib.Path,
    shard_root: pathlib.Path,
    manifest: dict[str, Any],
    stage: str,
    descriptor: Any,
) -> None:
    require_keys(
        descriptor,
        {
            "manifest",
            "provider_manifest",
            "tree_sha256",
            "files",
            "depends_on",
        },
        f"{stage} input descriptor",
    )
    request_path = workspace / manifest["request"]["path"]
    request = read_json(request_path, "shard request")
    expected = validate_provider_output(
        shard_root / stage, stage, request_path, request, manifest
    )
    expected["depends_on"] = expected_dependencies(manifest, stage)
    if descriptor != expected:
        raise RunnerError(f"{stage} input hashes or dependencies differ")


def validate_shard_manifest(
    workspace: pathlib.Path,
    plan: dict[str, Any],
    plan_sha256: str,
    run_id: str,
    expected_shard: dict[str, Any],
    manifest_path: pathlib.Path,
) -> dict[str, Any]:
    manifest = read_json(manifest_path, "shard manifest")
    require_keys(
        manifest,
        {
            "$schema",
            "schema",
            "format",
            "manifest_id",
            "run_id",
            "plan",
            "request",
            "shard",
            "status",
            "inputs",
            "hardware_timing",
        },
        "shard manifest",
    )
    if (
        manifest["$schema"] != SHARD_SCHEMA_ID
        or manifest["schema"] != SHARD_SCHEMA
        or manifest["format"] != FORMAT
    ):
        raise RunnerError("unsupported shard manifest schema or format")
    validate_identity(manifest, "manifest_id", "shard manifest")
    if manifest["run_id"] != run_id:
        raise RunnerError("shard manifest binds a different run")
    if manifest["plan"] != {
        "plan_id": plan["plan_id"],
        "sha256": plan_sha256,
    }:
        raise RunnerError("shard manifest binds a different plan")
    if manifest["shard"] != expected_shard:
        raise RunnerError("shard manifest schedule entry differs from the plan")
    if manifest["hardware_timing"] != {
        "status": "not-produced",
        "manifest": None,
    }:
        raise RunnerError("shard manifest must not contain runner timing evidence")

    request = require_keys(
        manifest["request"], {"request_id", "path", "sha256"}, "shard request binding"
    )
    expected_request_path = pathlib.PurePosixPath(
        "requests", f"{expected_shard['shard_id']}.json"
    )
    if request["path"] != expected_request_path.as_posix():
        raise RunnerError("shard request path is not canonical")
    request_path = workspace.joinpath(*expected_request_path.parts)
    if request_path.is_symlink() or not request_path.is_file():
        raise RunnerError("shard request is missing or is not a regular file")
    if sha256_file(request_path) != request["sha256"]:
        raise RunnerError("shard request byte hash differs")
    request_value = read_json(request_path, "shard request")
    validate_identity(request_value, "request_id", "shard request")
    expected_request = build_request(plan, plan_sha256, expected_shard)
    if (
        request_value != expected_request
        or request["request_id"] != request_value["request_id"]
    ):
        raise RunnerError("shard request differs from the plan expansion")

    status_value = manifest["status"]
    completed_inputs = STATUS_INPUT_COUNT.get(status_value)
    if completed_inputs is None:
        raise RunnerError("shard manifest status is unsupported")
    inputs = require_keys(manifest["inputs"], set(REQUIRED_INPUTS), "shard inputs")
    shard_root = manifest_path.parent
    for index, stage in enumerate(REQUIRED_INPUTS):
        descriptor = inputs[stage]
        if index < completed_inputs:
            if descriptor is None:
                raise RunnerError(f"{stage} input is missing at status {status_value}")
            validate_input_descriptor(
                workspace, shard_root, manifest, stage, descriptor
            )
        elif descriptor is not None:
            raise RunnerError(f"{stage} input is present before its status boundary")
    return manifest


def provider_paths(args: argparse.Namespace) -> dict[str, pathlib.Path]:
    return {
        "stim": args.stim_provider,
        "reference": args.reference_provider,
        "decoder-results": args.decoder_results_provider,
    }


def provider_descriptors(paths: dict[str, pathlib.Path]) -> dict[str, dict[str, Any]]:
    return {stage: provider_descriptor(path, stage) for stage, path in paths.items()}


def root_manifest_value(
    workspace: pathlib.Path,
    plan: dict[str, Any],
    plan_sha256: str,
    providers: dict[str, dict[str, Any]],
    run_id: str,
    maximum_concurrency: int,
) -> dict[str, Any]:
    summaries: list[dict[str, Any]] = []
    for shard in plan["sampling"]["shards"]:
        relative = pathlib.PurePosixPath("shards", shard["shard_id"], "manifest.json")
        manifest_path = workspace.joinpath(*relative.parts)
        manifest = validate_shard_manifest(
            workspace, plan, plan_sha256, run_id, shard, manifest_path
        )
        summaries.append(
            {
                "shard_id": shard["shard_id"],
                "path": relative.as_posix(),
                "status": manifest["status"],
                "manifest_sha256": sha256_file(manifest_path),
            }
        )
    return {
        "$schema": RUN_SCHEMA_ID,
        "schema": RUN_SCHEMA,
        "format": FORMAT,
        "run_id": run_id,
        "runner": {"name": RUNNER_NAME, "format": FORMAT},
        "plan": {
            "path": "plan.json",
            "plan_id": plan["plan_id"],
            "sha256": plan_sha256,
        },
        "providers": providers,
        "execution": execution_contract(maximum_concurrency),
        "required_inputs": list(REQUIRED_INPUTS),
        "hardware_timing": {
            "produced_by_runner": False,
            "accepted_as_input": False,
            "manifest": None,
        },
        "shards": summaries,
    }


def initialize_workspace(
    workspace: pathlib.Path,
    plan_path: pathlib.Path,
    plan: dict[str, Any],
    providers: dict[str, dict[str, Any]],
    maximum_concurrency: int,
) -> None:
    if workspace.exists():
        raise RunnerError(
            f"workspace already exists but has no resumable run manifest: {workspace}"
        )
    plan_data = plan_path.read_bytes()
    plan_sha256 = sha256_bytes(plan_data)
    run_id = run_id_for(plan["plan_id"], plan_sha256, providers, maximum_concurrency)
    workspace.parent.mkdir(parents=True, exist_ok=True)
    temporary = pathlib.Path(
        tempfile.mkdtemp(prefix=f".{workspace.name}.init-", dir=workspace.parent)
    )
    try:
        (temporary / "plan.json").write_bytes(plan_data)
        for shard in plan["sampling"]["shards"]:
            request = build_request(plan, plan_sha256, shard)
            request_relative = pathlib.PurePosixPath(
                "requests", f"{shard['shard_id']}.json"
            )
            request_path = temporary.joinpath(*request_relative.parts)
            atomic_write(request_path, request)
            request_sha256 = sha256_file(request_path)
            manifest = initial_shard_manifest(
                run_id,
                plan,
                plan_sha256,
                request,
                request_relative.as_posix(),
                request_sha256,
            )
            atomic_write(
                temporary / "shards" / shard["shard_id"] / "manifest.json",
                manifest,
            )
        root = root_manifest_value(
            temporary,
            plan,
            plan_sha256,
            providers,
            run_id,
            maximum_concurrency,
        )
        atomic_write(temporary / "run-manifest.json", root)
        os.replace(temporary, workspace)
    except Exception:
        shutil.rmtree(temporary, ignore_errors=True)
        raise


def validate_root_manifest(
    root: dict[str, Any],
    plan: dict[str, Any],
    plan_sha256: str,
    providers: dict[str, dict[str, Any]],
    maximum_concurrency: int,
) -> str:
    require_keys(
        root,
        {
            "$schema",
            "schema",
            "format",
            "run_id",
            "runner",
            "plan",
            "providers",
            "execution",
            "required_inputs",
            "hardware_timing",
            "shards",
        },
        "run manifest",
    )
    if (
        root["$schema"] != RUN_SCHEMA_ID
        or root["schema"] != RUN_SCHEMA
        or root["format"] != FORMAT
    ):
        raise RunnerError("unsupported run manifest schema or format")
    expected_run_id = run_id_for(
        plan["plan_id"], plan_sha256, providers, maximum_concurrency
    )
    expected_header = run_identity_content(
        plan["plan_id"], plan_sha256, providers, maximum_concurrency
    )
    if root["run_id"] != expected_run_id:
        raise RunnerError("run manifest identity differs from its plan/providers")
    if root["runner"] != expected_header["runner"]:
        raise RunnerError("run manifest runner identity differs")
    if root["plan"] != {
        "path": "plan.json",
        "plan_id": plan["plan_id"],
        "sha256": plan_sha256,
    }:
        raise RunnerError("run manifest plan binding differs")
    if root["providers"] != providers:
        raise RunnerError("provider hashes differ from the resumable run")
    if root["execution"] != expected_header["execution"]:
        raise RunnerError("run manifest execution contract differs")
    if root["required_inputs"] != expected_header["required_inputs"]:
        raise RunnerError("run manifest required inputs differ")
    if root["hardware_timing"] != expected_header["hardware_timing"]:
        raise RunnerError("run manifest must not contain runner timing evidence")
    if not isinstance(root["shards"], list):
        raise RunnerError("run manifest shard summary must be an array")
    return expected_run_id


def load_workspace(
    workspace: pathlib.Path,
    schedule: dict[str, Any],
    supplied_plan_path: pathlib.Path | None,
    supplied_providers: dict[str, dict[str, Any]] | None,
    supplied_maximum_concurrency: int | None,
    reconcile: bool,
) -> tuple[dict[str, Any], dict[str, Any], str, str]:
    root_path = workspace / "run-manifest.json"
    if not root_path.is_file() or root_path.is_symlink():
        raise RunnerError(f"workspace has no regular run-manifest.json: {workspace}")
    plan_path = workspace / "plan.json"
    if not plan_path.is_file() or plan_path.is_symlink():
        raise RunnerError("workspace plan.json is missing or is not a regular file")
    if supplied_plan_path is not None:
        try:
            if supplied_plan_path.read_bytes() != plan_path.read_bytes():
                raise RunnerError("supplied plan bytes differ from the workspace plan")
        except OSError as error:
            raise RunnerError(f"failed to compare supplied plan: {error}") from error
    plan = read_json(plan_path, "workspace run plan")
    validate_plan(plan, schedule)
    plan_sha256 = sha256_file(plan_path)
    root = read_json(root_path, "run manifest")
    stored_providers = root.get("providers")
    if supplied_providers is not None and stored_providers != supplied_providers:
        raise RunnerError("supplied provider hashes differ from the resumable run")
    if not isinstance(stored_providers, dict):
        raise RunnerError("run manifest providers must be an object")
    stored_execution = root.get("execution")
    if not isinstance(stored_execution, dict):
        raise RunnerError("run manifest execution contract must be an object")
    maximum_concurrency = require_uint(
        stored_execution.get("maximum_concurrency"),
        "run manifest maximum concurrency",
        1,
    )
    if maximum_concurrency > MAXIMUM_CONCURRENCY:
        raise RunnerError("run manifest maximum concurrency exceeds the hard bound")
    if (
        supplied_maximum_concurrency is not None
        and supplied_maximum_concurrency != maximum_concurrency
    ):
        raise RunnerError("supplied maximum concurrency differs from the resumable run")
    run_id = validate_root_manifest(
        root, plan, plan_sha256, stored_providers, maximum_concurrency
    )
    expected_root = root_manifest_value(
        workspace,
        plan,
        plan_sha256,
        stored_providers,
        run_id,
        maximum_concurrency,
    )
    if root != expected_root:
        if not reconcile:
            raise RunnerError(
                "run manifest shard summary is stale; resume with the run command"
            )
        atomic_write(root_path, expected_root)
        root = expected_root
    return root, plan, plan_sha256, run_id


def stage_arguments(
    provider: pathlib.Path,
    stage: str,
    request_path: pathlib.Path,
    output_path: pathlib.Path,
    shard_root: pathlib.Path,
) -> list[str]:
    arguments = [
        str(provider),
        "--stage",
        stage,
        "--request",
        str(request_path),
        "--output",
        str(output_path),
    ]
    if stage in ("reference", "decoder-results"):
        arguments.extend(
            ["--stim-manifest", str(shard_root / "stim" / "manifest.json")]
        )
    if stage == "decoder-results":
        arguments.extend(
            [
                "--reference-manifest",
                str(shard_root / "reference" / "manifest.json"),
            ]
        )
    return arguments


def run_stage(
    workspace: pathlib.Path,
    manifest_path: pathlib.Path,
    manifest: dict[str, Any],
    stage: str,
    provider: pathlib.Path,
) -> dict[str, Any]:
    shard_root = manifest_path.parent
    output_path = shard_root / stage
    partial_path = shard_root / f".{stage}.partial"
    request_path = workspace / manifest["request"]["path"]
    request = read_json(request_path, "shard request")
    if output_path.exists() or output_path.is_symlink():
        if manifest["inputs"][stage] is not None:
            validate_input_descriptor(
                workspace, shard_root, manifest, stage, manifest["inputs"][stage]
            )
            return manifest
        descriptor = validate_provider_output(
            output_path, stage, request_path, request, manifest
        )
    else:
        if partial_path.exists():
            if partial_path.is_symlink() or not partial_path.is_dir():
                raise RunnerError(f"stale {stage} partial output is not a directory")
            shutil.rmtree(partial_path)
        command = stage_arguments(
            provider, stage, request_path, partial_path, shard_root
        )
        try:
            subprocess.run(command, check=True)
        except OSError as error:
            raise RunnerError(f"failed to execute {stage} provider: {error}") from error
        except subprocess.CalledProcessError as error:
            raise RunnerError(
                f"{stage} provider failed with exit status {error.returncode}"
            ) from error
        if not partial_path.exists():
            raise RunnerError(f"{stage} provider did not create its output directory")
        descriptor = validate_provider_output(
            partial_path, stage, request_path, request, manifest
        )
        os.replace(partial_path, output_path)

    descriptor["depends_on"] = expected_dependencies(manifest, stage)
    manifest["inputs"][stage] = descriptor
    manifest["status"] = STAGE_STATUS[stage]
    manifest = with_identity(manifest, "manifest_id")
    atomic_write(manifest_path, manifest)
    return manifest


def refresh_root(
    workspace: pathlib.Path,
    plan: dict[str, Any],
    plan_sha256: str,
    providers: dict[str, dict[str, Any]],
    run_id: str,
    maximum_concurrency: int,
) -> dict[str, Any]:
    root = root_manifest_value(
        workspace,
        plan,
        plan_sha256,
        providers,
        run_id,
        maximum_concurrency,
    )
    atomic_write(workspace / "run-manifest.json", root)
    return root


def input_count_for(through: str) -> int:
    return REQUIRED_INPUTS.index(THROUGH_INPUT[through]) + 1


def summary(root: dict[str, Any], plan: dict[str, Any], through: str) -> dict[str, Any]:
    counts = {status: 0 for status in STATUS_INPUT_COUNT}
    completed_input_counts: list[int] = []
    for shard in root["shards"]:
        status = shard["status"]
        counts[status] += 1
        completed_input_counts.append(STATUS_INPUT_COUNT[status])
    total = len(root["shards"])
    stage_completion: dict[str, dict[str, Any]] = {}
    for stage in THROUGH_STAGES:
        required_count = input_count_for(stage)
        completed = sum(count >= required_count for count in completed_input_counts)
        stage_completion[stage] = {
            "complete_shards": completed,
            "pending_shards": total - completed,
            "complete": completed == total,
        }
    target = stage_completion[through]
    run_completed = stage_completion["decoder"]["complete_shards"]
    completed_through = None
    for stage in THROUGH_STAGES:
        if stage_completion[stage]["complete"]:
            completed_through = stage
    run_complete = run_completed == total
    return {
        "run_id": root["run_id"],
        "plan_id": plan["plan_id"],
        "mode": plan["mode"],
        "campaign": plan["campaign"],
        "distance": plan["experiment"]["distance"],
        "total_shards": total,
        "through": through,
        "stage_complete_shards": target["complete_shards"],
        "stage_pending_shards": target["pending_shards"],
        "stage_complete": target["complete"],
        "completed_through": completed_through,
        "stage_completion": stage_completion,
        "complete_shards": run_completed,
        "pending_shards": total - run_completed,
        "status_counts": counts,
        "total_shots": plan["sampling"]["total_shots"],
        "maximum_concurrency": root["execution"]["maximum_concurrency"],
        "stream_encoding": root["execution"]["stream_encoding"],
        "hardware_timing_produced": False,
        "run_complete": run_complete,
        "complete": run_complete,
    }


def execute_shard(
    workspace: pathlib.Path,
    plan: dict[str, Any],
    plan_sha256: str,
    run_id: str,
    shard: dict[str, Any],
    paths: dict[str, pathlib.Path],
    descriptors: dict[str, dict[str, Any]],
    target_input_count: int,
) -> None:
    shard_id = shard["shard_id"]
    manifest_path = workspace / "shards" / shard_id / "manifest.json"
    manifest = validate_shard_manifest(
        workspace, plan, plan_sha256, run_id, shard, manifest_path
    )
    for stage in REQUIRED_INPUTS[:target_input_count]:
        if manifest["inputs"][stage] is None:
            if provider_descriptor(paths[stage], stage) != descriptors[stage]:
                raise RunnerError(
                    f"{stage} provider changed after the run identity was checked"
                )
            manifest = run_stage(
                workspace, manifest_path, manifest, stage, paths[stage]
            )


def run_command(args: argparse.Namespace) -> int:
    schedule = load_schedule(args.schedule)
    plan = read_json(args.plan, "run plan")
    validate_plan(plan, schedule)
    paths = provider_paths(args)
    descriptors = provider_descriptors(paths)
    if not (args.workspace / "run-manifest.json").exists():
        initialize_workspace(args.workspace, args.plan, plan, descriptors, args.jobs)
    root, plan, plan_sha256, run_id = load_workspace(
        args.workspace,
        schedule,
        args.plan,
        descriptors,
        args.jobs,
        reconcile=True,
    )

    selected = set(args.shard or [])
    known = {shard["shard_id"] for shard in plan["sampling"]["shards"]}
    unknown = selected - known
    if unknown:
        raise RunnerError(f"requested unknown shards: {sorted(unknown)}")
    target_input_count = input_count_for(args.through)
    status_by_shard = {item["shard_id"]: item["status"] for item in root["shards"]}
    pending = [
        shard
        for shard in plan["sampling"]["shards"]
        if (not selected or shard["shard_id"] in selected)
        and STATUS_INPUT_COUNT[status_by_shard[shard["shard_id"]]]
        < target_input_count
    ]
    if args.max_shards is not None:
        pending = pending[: args.max_shards]

    errors: list[tuple[str, Exception]] = []
    if not args.dry_run and pending:
        with concurrent.futures.ThreadPoolExecutor(
            max_workers=args.jobs, thread_name_prefix="qshell-shard"
        ) as executor:
            futures = {
                executor.submit(
                    execute_shard,
                    args.workspace,
                    plan,
                    plan_sha256,
                    run_id,
                    shard,
                    paths,
                    descriptors,
                    target_input_count,
                ): shard["shard_id"]
                for shard in pending
            }
            for future in concurrent.futures.as_completed(futures):
                shard_id = futures[future]
                try:
                    future.result()
                except Exception as error:
                    errors.append((shard_id, error))

    root = refresh_root(
        args.workspace,
        plan,
        plan_sha256,
        descriptors,
        run_id,
        args.jobs,
    )
    if errors:
        details = "; ".join(
            f"{shard_id}: {error}"
            for shard_id, error in sorted(errors, key=lambda item: item[0])
        )
        raise RunnerError(f"one or more shards failed: {details}")
    result = summary(root, plan, args.through)
    result["selected_shards"] = len(pending)
    result["dry_run"] = args.dry_run
    print(json.dumps(result, sort_keys=True))
    return 0


def plan_command(args: argparse.Namespace) -> int:
    schedule = load_schedule(args.schedule)
    plan = build_plan(
        schedule, args.campaign, args.distance, args.smoke, args.extension_shards
    )
    validate_plan(plan, schedule)
    data = formatted_bytes(plan)
    if args.output.exists():
        try:
            if args.output.read_bytes() != data:
                raise RunnerError(
                    f"refusing to replace a different plan: {args.output}"
                )
        except OSError as error:
            raise RunnerError(f"failed to inspect output plan: {error}") from error
    else:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_bytes(data)
    print(plan["plan_id"])
    return 0


def status_command(args: argparse.Namespace) -> int:
    schedule = load_schedule(args.schedule)
    root, plan, _, _ = load_workspace(
        args.workspace, schedule, None, None, None, reconcile=False
    )
    result = summary(root, plan, args.through)
    print(json.dumps(result, sort_keys=True))
    if args.require_complete and not result["run_complete"]:
        return 1
    return 0


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog=RUNNER_NAME, description=__doc__)
    parser.add_argument(
        "--schedule", type=pathlib.Path, default=default_schedule_path()
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    plan_parser = subparsers.add_parser(
        "plan", help="materialize one frozen publication or smoke shard plan"
    )
    plan_parser.add_argument("--campaign", choices=("replay", "ler"), required=True)
    plan_parser.add_argument("--distance", choices=(3, 9), type=int, required=True)
    plan_parser.add_argument("--extension-shards", type=int, default=0)
    plan_parser.add_argument("--smoke", action="store_true")
    plan_parser.add_argument("--output", type=pathlib.Path, required=True)
    plan_parser.set_defaults(action=plan_command)

    run_parser = subparsers.add_parser(
        "run", help="run or resume the three-provider pipeline for selected shards"
    )
    run_parser.add_argument("--plan", type=pathlib.Path, required=True)
    run_parser.add_argument("--workspace", type=pathlib.Path, required=True)
    run_parser.add_argument(
        "--through",
        choices=THROUGH_STAGES,
        default="decoder",
        help="last provider stage to complete (default: decoder)",
    )
    run_parser.add_argument("--stim-provider", type=pathlib.Path, required=True)
    run_parser.add_argument("--reference-provider", type=pathlib.Path, required=True)
    run_parser.add_argument(
        "--decoder-results-provider", type=pathlib.Path, required=True
    )
    run_parser.add_argument("--shard", action="append")
    run_parser.add_argument("--max-shards", type=int)
    run_parser.add_argument(
        "--jobs",
        "--max-concurrency",
        dest="jobs",
        type=int,
        default=1,
        help=f"maximum concurrent shards (hard limit {MAXIMUM_CONCURRENCY})",
    )
    run_parser.add_argument(
        "--dry-run",
        action="store_true",
        help="materialize and verify requests without invoking providers",
    )
    run_parser.set_defaults(action=run_command)

    status_parser = subparsers.add_parser(
        "status", help="verify all hashes and report resumable run progress"
    )
    status_parser.add_argument("--workspace", type=pathlib.Path, required=True)
    status_parser.add_argument(
        "--through",
        choices=THROUGH_STAGES,
        default="decoder",
        help="stage boundary reported by stage_complete (default: decoder)",
    )
    status_parser.add_argument("--require-complete", action="store_true")
    status_parser.set_defaults(action=status_command)

    args = parser.parse_args(list(argv))
    if getattr(args, "extension_shards", 0) < 0:
        parser.error("--extension-shards must be nonnegative")
    if getattr(args, "max_shards", None) is not None and args.max_shards < 1:
        parser.error("--max-shards must be positive")
    jobs = getattr(args, "jobs", 1)
    if jobs < 1 or jobs > MAXIMUM_CONCURRENCY:
        parser.error(
            f"--jobs/--max-concurrency must be between 1 and {MAXIMUM_CONCURRENCY}"
        )
    return args


def main(argv: Iterable[str] = sys.argv[1:]) -> int:
    try:
        args = parse_args(argv)
        return args.action(args)
    except RunnerError as error:
        print(f"{RUNNER_NAME}: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
