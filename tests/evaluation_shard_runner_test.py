#!/usr/bin/env python3
"""Public contract checks for frozen plans and resumable shard execution."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import shutil
import stat
import subprocess
import sys
import tempfile
from collections.abc import Iterable
from typing import Any

import jsonschema

SCHEDULE_SHA256 = "0e8dd18251e78f51690207ce146589da93786731e7b396f1dcf65b7545a20155"
EXPECTED_PLAN_HASHES = {
    ("replay", 3): "d527e5538c7a07fc62f02998565c399015d5bddce7ee64b4a1966e3ea8dcf17a",
    ("replay", 9): "ded772e51a28e8d9975891544bc3cb6a82fe8a6837a29d411d292fcf09177d6e",
    ("ler", 3): "4a46f469783d1ec6312bdc3c443dd152034e17974729c81d1fc05821390d1594",
    ("ler", 9): "0228c26ff0847428dd1a0aaccc643390ee11222ef3281e4eb470a76470772182",
}
EXPECTED_PLAN_IDS = {
    (
        "replay",
        3,
    ): "sha256:5f0fa6102e66b35b526849feb07126630172d40e55303fee469f2d91dfc03bba",
    (
        "replay",
        9,
    ): "sha256:2f27a3b43fe0e11d0caecddbef5e35fce7f7e525a6e9142d68b6bbb2af3ebee0",
    (
        "ler",
        3,
    ): "sha256:7fd53a6b108da82cfe1b81876ffa4e6eaa7c75016d853a967fcaae0abe2e2c4e",
    (
        "ler",
        9,
    ): "sha256:2ce5fcefa54e197b595702476a241390232ada0ae8aa9583803d593b937b3174",
}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def sha256_file(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read_json(path: pathlib.Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    require(isinstance(value, dict), f"expected JSON object: {path}")
    return value


def run(
    arguments: list[str],
    *,
    env: dict[str, str] | None = None,
    expected: int = 0,
) -> subprocess.CompletedProcess[str]:
    completed = subprocess.run(
        arguments,
        check=False,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
    )
    if completed.returncode != expected:
        raise AssertionError(
            f"command returned {completed.returncode}, expected {expected}: "
            f"{arguments}\nstdout:\n{completed.stdout}\nstderr:\n{completed.stderr}"
        )
    return completed


def invoke(
    runner: pathlib.Path,
    schedule: pathlib.Path,
    *arguments: str,
    env: dict[str, str] | None = None,
    expected: int = 0,
) -> subprocess.CompletedProcess[str]:
    return run(
        [str(runner), "--schedule", str(schedule), *arguments],
        env=env,
        expected=expected,
    )


def schema_validator(source: pathlib.Path, filename: str) -> jsonschema.Validator:
    schema = read_json(source / "contracts" / filename)
    jsonschema.Draft202012Validator.check_schema(schema)
    return jsonschema.Draft202012Validator(schema)


def validate_file(validator: jsonschema.Validator, path: pathlib.Path) -> None:
    validator.validate(read_json(path))


def intervals(schedule: dict[str, Any]) -> list[tuple[int, int, str]]:
    result: list[tuple[int, int, str]] = []
    for campaign_name, campaign in schedule["campaigns"].items():
        for range_name in ("base", "extension", "smoke"):
            value = campaign[range_name]
            result.append(
                (
                    int(value["seed_first"], 16),
                    int(value["seed_last"], 16),
                    f"{campaign_name}.{range_name}",
                )
            )
    return sorted(result)


def plan_path(root: pathlib.Path, campaign: str, distance: int) -> pathlib.Path:
    return root / f"{campaign}-d{distance}.json"


def generate_plan(
    runner: pathlib.Path,
    schedule: pathlib.Path,
    output: pathlib.Path,
    campaign: str,
    distance: int,
    *extra: str,
    expected: int = 0,
) -> subprocess.CompletedProcess[str]:
    return invoke(
        runner,
        schedule,
        "plan",
        "--campaign",
        campaign,
        "--distance",
        str(distance),
        "--output",
        str(output),
        *extra,
        expected=expected,
    )


def check_plans(
    runner: pathlib.Path, source: pathlib.Path, output: pathlib.Path
) -> None:
    schedule_path = source / "contracts/evaluation-shard-schedules.json"
    schedule = read_json(schedule_path)
    require(sha256_file(schedule_path) == SCHEDULE_SHA256, "frozen schedule hash")
    schema_validator(source, "evaluation-shard-schedules.schema.json").validate(
        schedule
    )
    seed_intervals = intervals(schedule)
    for previous, current in zip(seed_intervals, seed_intervals[1:], strict=False):
        require(
            current[0] > previous[1],
            f"seed ranges overlap: {previous[2]} and {current[2]}",
        )

    output.mkdir(parents=True)
    plan_validator = schema_validator(source, "evaluation-run-plan.schema.json")
    plans: dict[tuple[str, int], dict[str, Any]] = {}
    for campaign in ("replay", "ler"):
        expected_shots = 100_000 if campaign == "replay" else 2_500_000
        expected_total = 1_000_000 if campaign == "replay" else 25_000_000
        expected_seed = (
            0x515348454C4C0000 if campaign == "replay" else 0x515348454C4C1000
        )
        for distance in (3, 9):
            path = plan_path(output, campaign, distance)
            generate_plan(runner, schedule_path, path, campaign, distance)
            plan = read_json(path)
            plan_validator.validate(plan)
            plans[(campaign, distance)] = plan
            sampling = plan["sampling"]
            require(plan["mode"] == "publication", "publication plan mode")
            require(plan["experiment"]["rounds"] == distance, "rounds = distance")
            require(sampling["base_shards"] == 10, "base shard count")
            require(sampling["extension_shards"] == 0, "default extension count")
            require(sampling["smoke_shards"] == 0, "publication smoke count")
            require(sampling["total_shards"] == 10, "total shard count")
            require(sampling["shots_per_shard"] == expected_shots, "shard shots")
            require(sampling["total_shots"] == expected_total, "campaign shots")
            require(
                [item["seed"] for item in sampling["shards"]]
                == list(range(expected_seed, expected_seed + 10)),
                "frozen base seeds",
            )
            require(
                all(item["shots"] == expected_shots for item in sampling["shards"]),
                "uniform frozen shard size",
            )
            require(
                plan["required_inputs"] == ["stim", "reference", "decoder-results"],
                "provider inputs",
            )
            require(
                plan["hardware_timing"]
                == {
                    "produced_by_runner": False,
                    "accepted_as_input": False,
                    "policy": "hardware-completion-timing-must-be-supplied-and-joined-by-a-separate-measurement-contract",
                },
                "no-timing boundary",
            )
            require(
                sha256_file(path) == EXPECTED_PLAN_HASHES[(campaign, distance)],
                f"exact {campaign} d{distance} plan file hash",
            )
            require(
                plan["plan_id"] == EXPECTED_PLAN_IDS[(campaign, distance)],
                f"exact {campaign} d{distance} plan identity",
            )

    require(
        plans[("replay", 3)]["sampling"]["shards"]
        == plans[("replay", 9)]["sampling"]["shards"],
        "replay schedule must be distance-independent",
    )
    require(
        plans[("ler", 3)]["sampling"]["shards"]
        == plans[("ler", 9)]["sampling"]["shards"],
        "LER schedule must be distance-independent",
    )

    for campaign in ("replay", "ler"):
        extension_path = output / f"{campaign}-extension.json"
        generate_plan(
            runner,
            schedule_path,
            extension_path,
            campaign,
            3,
            "--extension-shards",
            "3",
        )
        extension = read_json(extension_path)
        plan_validator.validate(extension)
        shards = extension["sampling"]["shards"]
        extension_range = extension["sampling"]["seed_ranges"]["extension"]
        require(len(shards) == 13, "extension plan shard count")
        require(
            [item["seed"] for item in shards[-3:]]
            == list(
                range(
                    extension_range["seed_first"],
                    extension_range["seed_first"] + 3,
                )
            ),
            "extension seeds use their predeclared range",
        )
        require(
            set(item["seed"] for item in shards[:10]).isdisjoint(
                item["seed"] for item in shards[-3:]
            ),
            "base and extension seeds are disjoint",
        )

        smoke_path = output / f"{campaign}-smoke.json"
        generate_plan(runner, schedule_path, smoke_path, campaign, 3, "--smoke")
        smoke = read_json(smoke_path)
        plan_validator.validate(smoke)
        require(smoke["mode"] == "smoke", "smoke plan mode")
        require(smoke["sampling"]["base_shards"] == 0, "smoke base count")
        require(smoke["sampling"]["smoke_shards"] == 2, "smoke shard count")
        require(smoke["sampling"]["shots_per_shard"] == 4, "smoke shard size")
        require(smoke["sampling"]["total_shots"] == 8, "smoke total size")

    generate_plan(
        runner,
        schedule_path,
        output / "invalid-extension.json",
        "ler",
        3,
        "--extension-shards",
        "257",
        expected=1,
    )
    generate_plan(
        runner,
        schedule_path,
        output / "invalid-smoke-extension.json",
        "replay",
        3,
        "--smoke",
        "--extension-shards",
        "1",
        expected=1,
    )

    sums = output / "SHA256SUMS"
    with sums.open("w", encoding="utf-8") as stream:
        for path in sorted(output.glob("*.json")):
            stream.write(f"{sha256_file(path)}  {path.name}\n")
    print("EVALUATION_SHARD_PLANS_PASS")


def runner_arguments(
    runner: pathlib.Path,
    schedule: pathlib.Path,
    plan: pathlib.Path,
    workspace: pathlib.Path,
    provider: pathlib.Path,
    *extra: str,
) -> tuple[str, ...]:
    return (
        str(runner),
        "--schedule",
        str(schedule),
        "run",
        "--plan",
        str(plan),
        "--workspace",
        str(workspace),
        "--stim-provider",
        str(provider),
        "--reference-provider",
        str(provider),
        "--decoder-results-provider",
        str(provider),
        *extra,
    )


def has_forbidden_inline_rows(value: Any) -> bool:
    if isinstance(value, dict):
        if set(value) & {"events", "predictions", "outcomes"}:
            return True
        return any(has_forbidden_inline_rows(item) for item in value.values())
    if isinstance(value, list):
        return any(has_forbidden_inline_rows(item) for item in value)
    return False


def validate_workspace(
    source: pathlib.Path, workspace: pathlib.Path, *, require_complete: bool = True
) -> None:
    validate_file(
        schema_validator(source, "evaluation-run-plan.schema.json"),
        workspace / "plan.json",
    )
    run_manifest = read_json(workspace / "run-manifest.json")
    schema_validator(source, "evaluation-run-manifest-2.schema.json").validate(
        run_manifest
    )
    require(run_manifest["format"] == 2, "format-2 run manifest")
    require(
        run_manifest["execution"]["inline_event_arrays"] is False,
        "artifact-backed run contract",
    )
    require(not has_forbidden_inline_rows(run_manifest), "no inline rows in run")
    request_validator = schema_validator(
        source, "evaluation-shard-request-2.schema.json"
    )
    shard_validator = schema_validator(
        source, "evaluation-shard-manifest-2.schema.json"
    )
    provider_validator = schema_validator(
        source, "evaluation-provider-manifest-2.schema.json"
    )
    for path in sorted((workspace / "requests").glob("*.json")):
        request = read_json(path)
        request_validator.validate(request)
        require(request["format"] == 2, "format-2 shard request")
        require(
            request["stream_contract"]["record_count"] == request["shard"]["shots"],
            "request stream count",
        )
        require(not has_forbidden_inline_rows(request), "no inline rows in request")
    for path in sorted((workspace / "shards").glob("*/manifest.json")):
        shard_validator.validate(read_json(path))
        value = read_json(path)
        expected_status = "complete" if require_complete else "pending"
        require(value["status"] == expected_status, "expected shard status")
        require(value["format"] == 2, "format-2 shard checkpoint")
        require(
            value["hardware_timing"] == {"status": "not-produced", "manifest": None},
            "shard timing boundary",
        )
        require(
            set(value["inputs"]) == {"stim", "reference", "decoder-results"},
            "three input classes",
        )
        for stage, descriptor in value["inputs"].items():
            if not require_complete:
                require(descriptor is None, "dry-run input remains pending")
                continue
            require(descriptor is not None, "completed input descriptor")
            require(
                descriptor["tree_sha256"]
                == hashlib.sha256(
                    json.dumps(
                        descriptor["files"],
                        sort_keys=True,
                        separators=(",", ":"),
                    ).encode("utf-8")
                ).hexdigest(),
                "exact tree hash",
            )
            provider_path = path.parent / stage / "manifest.json"
            provider = read_json(provider_path)
            provider_validator.validate(provider)
            require(provider["format"] == 2, "format-2 provider manifest")
            require(not has_forbidden_inline_rows(provider), "no inline provider rows")
            require(
                provider["streams"][0]["record_count"] == value["shard"]["shots"],
                "provider stream count",
            )
            require(
                descriptor["provider_manifest"]["manifest_id"]
                == provider["manifest_id"],
                "provider checkpoint identity",
            )


def workspace_hashes(workspace: pathlib.Path) -> dict[str, str]:
    result: dict[str, str] = {}
    for path in sorted(workspace.rglob("*")):
        if path.is_file():
            result[path.relative_to(workspace).as_posix()] = sha256_file(path)
    return result


def check_smoke(runner: pathlib.Path, source: pathlib.Path) -> None:
    schedule = source / "contracts/evaluation-shard-schedules.json"
    provider_fixture = source / "tests/fixtures/evaluation/shard-provider.py"
    require(
        provider_fixture.stat().st_mode & stat.S_IXUSR != 0,
        "fixture provider executable",
    )
    with tempfile.TemporaryDirectory() as temporary:
        root = pathlib.Path(temporary)
        provider = root / "fixture-provider"
        provider.write_text(
            f"#!{sys.executable}\n"
            "import runpy\n"
            f"runpy.run_path({str(provider_fixture)!r}, run_name='__main__')\n",
            encoding="utf-8",
        )
        provider.chmod(provider.stat().st_mode | stat.S_IXUSR)
        plan = root / "smoke-plan.json"
        generate_plan(runner, schedule, plan, "replay", 3, "--smoke")

        workspace = root / "run"
        log = root / "provider.log"
        env = os.environ.copy()
        env["QSHELL_PROVIDER_LOG"] = str(log)
        run(
            list(
                runner_arguments(
                    runner,
                    schedule,
                    plan,
                    workspace,
                    provider,
                    "--max-shards",
                    "1",
                )
            ),
            env=env,
        )
        first_summary = json.loads(
            invoke(runner, schedule, "status", "--workspace", str(workspace)).stdout
        )
        require(first_summary["complete_shards"] == 1, "bounded first smoke run")
        require(first_summary["pending_shards"] == 1, "resumable pending shard")
        require(
            len(log.read_text(encoding="utf-8").splitlines()) == 3,
            "first provider calls",
        )

        run(
            list(runner_arguments(runner, schedule, plan, workspace, provider)),
            env=env,
        )
        complete_status = invoke(
            runner,
            schedule,
            "status",
            "--workspace",
            str(workspace),
            "--require-complete",
        )
        require(json.loads(complete_status.stdout)["complete"], "complete smoke run")
        calls = log.read_text(encoding="utf-8").splitlines()
        require(len(calls) == 6, "exactly three providers per smoke shard")
        run(
            list(runner_arguments(runner, schedule, plan, workspace, provider)),
            env=env,
        )
        require(
            log.read_text(encoding="utf-8").splitlines() == calls,
            "completed resume must not rerun providers",
        )
        validate_workspace(source, workspace)

        first_shard = workspace / "shards/replay-smoke-0000"
        records = first_shard / "stim/records.jsonl"
        original_records = records.read_bytes()
        records.write_bytes(original_records + b"{}\n")
        rejected = invoke(
            runner,
            schedule,
            "status",
            "--workspace",
            str(workspace),
            expected=1,
        )
        require("hashes or chunks" in rejected.stderr, "tampered stream diagnostic")
        records.write_bytes(original_records)

        request_path = workspace / "requests/replay-smoke-0000.json"
        original_request = request_path.read_bytes()
        request_path.write_bytes(original_request + b" \n")
        rejected_request = invoke(
            runner,
            schedule,
            "status",
            "--workspace",
            str(workspace),
            expected=1,
        )
        require(
            "request byte hash differs" in rejected_request.stderr,
            "tampered request diagnostic",
        )
        request_path.write_bytes(original_request)
        invoke(
            runner,
            schedule,
            "status",
            "--workspace",
            str(workspace),
            "--require-complete",
        )

        interrupted = root / "interrupted"
        interrupted_log = root / "interrupted.log"
        failure_state = root / "failed-once"
        interrupted_env = os.environ.copy()
        interrupted_env.update(
            {
                "QSHELL_PROVIDER_LOG": str(interrupted_log),
                "QSHELL_PROVIDER_FAIL_ONCE_STAGE": "reference",
                "QSHELL_PROVIDER_FAIL_STATE": str(failure_state),
            }
        )
        run(
            list(runner_arguments(runner, schedule, plan, interrupted, provider)),
            env=interrupted_env,
            expected=1,
        )
        partial = read_json(interrupted / "shards/replay-smoke-0000/manifest.json")
        require(partial["status"] == "stim-complete", "stage checkpoint status")
        require(partial["inputs"]["stim"] is not None, "Stim checkpoint retained")
        require(partial["inputs"]["reference"] is None, "failed stage not committed")
        require(
            (interrupted / "shards/replay-smoke-0000/.reference.partial").is_dir(),
            "failed streamed output remains uncommitted",
        )
        run(
            list(runner_arguments(runner, schedule, plan, interrupted, provider)),
            env=interrupted_env,
        )
        interrupted_calls = interrupted_log.read_text(encoding="utf-8").splitlines()
        require(
            interrupted_calls.count("replay-smoke-0000 stim") == 1,
            "resume must not rerun completed Stim input",
        )
        require(
            interrupted_calls.count("replay-smoke-0000 reference") == 2,
            "failed reference input retried once",
        )
        validate_workspace(source, interrupted)
        require(
            not (interrupted / "shards/replay-smoke-0000/.reference.partial").exists(),
            "resume removes stale partial stream",
        )
        require(
            workspace_hashes(workspace) == workspace_hashes(interrupted),
            "resumed and uninterrupted manifests must have exact equal hashes",
        )

        concurrency_workspace = root / "concurrency-run"
        concurrency_state = root / "concurrency.json"
        concurrency_env = os.environ.copy()
        concurrency_env.update(
            {
                "QSHELL_PROVIDER_CONCURRENCY_STATE": str(concurrency_state),
                "QSHELL_PROVIDER_DELAY_MS": "200",
            }
        )
        concurrent_result = run(
            list(
                runner_arguments(
                    runner,
                    schedule,
                    plan,
                    concurrency_workspace,
                    provider,
                    "--jobs",
                    "2",
                )
            ),
            env=concurrency_env,
        )
        concurrent_summary = json.loads(concurrent_result.stdout)
        concurrency = read_json(concurrency_state)
        require(concurrency == {"active": 0, "maximum": 2}, "bounded concurrency")
        require(
            concurrent_summary["maximum_concurrency"] == 2,
            "manifest-bound concurrency",
        )
        validate_workspace(source, concurrency_workspace)
        changed_limit = run(
            list(
                runner_arguments(
                    runner,
                    schedule,
                    plan,
                    concurrency_workspace,
                    provider,
                    "--jobs",
                    "1",
                )
            ),
            expected=1,
        )
        require(
            "maximum concurrency differs" in changed_limit.stderr,
            "resume rejects changed concurrency",
        )
        invoke(
            runner,
            schedule,
            "run",
            "--plan",
            str(plan),
            "--workspace",
            str(root / "invalid-concurrency"),
            "--stim-provider",
            str(provider),
            "--reference-provider",
            str(provider),
            "--decoder-results-provider",
            str(provider),
            "--jobs",
            "33",
            expected=2,
        )

        dry_plan = root / "replay-d3-100k-plan.json"
        generate_plan(runner, schedule, dry_plan, "replay", 3)
        dry_workspace = root / "dry-100k"
        dry_log = root / "dry-provider.log"
        dry_env = os.environ.copy()
        dry_env["QSHELL_PROVIDER_LOG"] = str(dry_log)
        dry_result = run(
            list(
                runner_arguments(
                    runner,
                    schedule,
                    dry_plan,
                    dry_workspace,
                    provider,
                    "--jobs",
                    "2",
                    "--max-shards",
                    "1",
                    "--dry-run",
                )
            ),
            env=dry_env,
        )
        dry_summary = json.loads(dry_result.stdout)
        require(dry_summary["dry_run"], "100k path is explicitly dry")
        require(dry_summary["selected_shards"] == 1, "one selected 100k shard")
        require(dry_summary["complete_shards"] == 0, "dry run executes no shard")
        require(not dry_log.exists(), "dry run invokes no provider")
        dry_request = read_json(dry_workspace / "requests/replay-base-0000.json")
        require(dry_request["shard"]["shots"] == 100_000, "100k request size")
        require(
            dry_request["stream_contract"]["record_count"] == 100_000,
            "100k streamed record contract",
        )
        require(not has_forbidden_inline_rows(dry_request), "100k request is compact")
        require(
            (dry_workspace / "requests/replay-base-0000.json").stat().st_size < 8192,
            "100k request has constant-size metadata",
        )
        require(
            not any(
                (dry_workspace / "shards" / shard["shard_id"] / stage).exists()
                for shard in read_json(dry_plan)["sampling"]["shards"]
                for stage in ("stim", "reference", "decoder-results")
            ),
            "100k dry run materializes no provider output",
        )
        validate_workspace(source, dry_workspace, require_complete=False)

        changed_provider = root / "changed-provider"
        shutil.copy2(provider, changed_provider)
        changed_provider.chmod(changed_provider.stat().st_mode | stat.S_IXUSR)
        changed_workspace = root / "changed-provider-run"
        run(
            list(
                runner_arguments(
                    runner,
                    schedule,
                    plan,
                    changed_workspace,
                    changed_provider,
                    "--max-shards",
                    "1",
                )
            )
        )
        with changed_provider.open("a", encoding="utf-8") as stream:
            stream.write("\n# provider identity changed\n")
        changed = run(
            list(
                runner_arguments(
                    runner,
                    schedule,
                    plan,
                    changed_workspace,
                    changed_provider,
                )
            ),
            expected=1,
        )
        require("provider hashes differ" in changed.stderr, "provider drift rejection")

    print("EVALUATION_SHARD_RUNNER_SMOKE_PASS")


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--runner", type=pathlib.Path, required=True)
    parser.add_argument("--source", type=pathlib.Path, required=True)
    parser.add_argument("--mode", choices=("plans", "smoke"), required=True)
    parser.add_argument("--output", type=pathlib.Path)
    return parser.parse_args(list(argv))


def main(argv: Iterable[str] = sys.argv[1:]) -> int:
    args = parse_args(argv)
    if args.mode == "plans":
        require(args.output is not None, "plan mode requires --output")
        check_plans(args.runner, args.source, args.output)
    else:
        check_smoke(args.runner, args.source)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
