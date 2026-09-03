#!/usr/bin/env python3
"""Deterministic provider fixture for the evaluation shard runner checks."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import pathlib
import sys
from collections.abc import Iterable
from typing import Any


def sha256_file(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read_json(path: pathlib.Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        raise ValueError(f"expected a JSON object: {path}")
    return value


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--stage", choices=("stim", "reference", "decoder-results"), required=True
    )
    parser.add_argument("--request", type=pathlib.Path, required=True)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    parser.add_argument("--stim-manifest", type=pathlib.Path)
    parser.add_argument("--reference-manifest", type=pathlib.Path)
    return parser.parse_args(list(argv))


def main(argv: Iterable[str] = sys.argv[1:]) -> int:
    args = parse_args(argv)
    request = read_json(args.request)
    shard_id = request["shard"]["shard_id"]
    log_path = os.environ.get("QSHELL_PROVIDER_LOG")
    if log_path:
        with pathlib.Path(log_path).open("a", encoding="utf-8") as output:
            output.write(f"{shard_id} {args.stage}\n")

    fail_stage = os.environ.get("QSHELL_PROVIDER_FAIL_ONCE_STAGE")
    fail_state = os.environ.get("QSHELL_PROVIDER_FAIL_STATE")
    if fail_stage == args.stage and fail_state:
        marker = pathlib.Path(fail_state)
        if not marker.exists():
            marker.write_text(args.stage + "\n", encoding="utf-8")
            return 23

    if args.output.exists():
        raise ValueError("provider output must not already exist")
    args.output.mkdir(parents=True)
    inputs = {"request_sha256": sha256_file(args.request)}
    if args.stage in ("reference", "decoder-results"):
        if args.stim_manifest is None:
            raise ValueError("later provider stage has no Stim manifest")
        inputs["stim_manifest_sha256"] = sha256_file(args.stim_manifest)
    if args.stage == "decoder-results":
        if args.reference_manifest is None:
            raise ValueError("decoder-result stage has no reference manifest")
        inputs["reference_manifest_sha256"] = sha256_file(args.reference_manifest)

    payload = hashlib.sha256(
        json.dumps(
            {
                "stage": args.stage,
                "request_id": request["request_id"],
                "inputs": inputs,
            },
            sort_keys=True,
            separators=(",", ":"),
        ).encode("utf-8")
    ).digest()
    payload_path = args.output / "payload.bin"
    payload_path.write_bytes(payload)
    manifest = {
        "schema": "qshell-evaluation-provider-fixture",
        "format": 1,
        "test_only": True,
        "stage": args.stage,
        "request_id": request["request_id"],
        "plan_id": request["plan"]["plan_id"],
        "shard_id": shard_id,
        "seed": request["shard"]["seed"],
        "shots": request["shard"]["shots"],
        "inputs": inputs,
        "payload": {
            "path": payload_path.name,
            "bytes": len(payload),
            "sha256": sha256_file(payload_path),
        },
        "hardware_timing_included": False,
    }
    (args.output / "manifest.json").write_text(
        json.dumps(manifest, sort_keys=True, indent=2) + "\n", encoding="utf-8"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
