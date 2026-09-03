#!/usr/bin/env python3
"""Deterministic streamed provider fixture for evaluation shard checks."""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import hashlib
import json
import os
import pathlib
import sys
import time
from collections.abc import Iterable, Iterator
from typing import Any

FORMAT = 2
PROTOCOL = "qshell-evaluation-provider/v2"
SCHEMA = "qshell-evaluation-provider-manifest"
SCHEMA_ID = (
    "https://tum-dse.github.io/qshell/schemas/evaluation-provider-manifest-2.json"
)
CHUNK_BYTES = 1024 * 1024
RECORD_KINDS = {
    "stim": "stim-events",
    "reference": "reference-predictions",
    "decoder-results": "decoder-outcomes",
}


def canonical_bytes(value: Any) -> bytes:
    return json.dumps(
        value, sort_keys=True, separators=(",", ":"), ensure_ascii=True
    ).encode("utf-8")


def sha256_file(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        while chunk := source.read(CHUNK_BYTES):
            digest.update(chunk)
    return digest.hexdigest()


def read_json(path: pathlib.Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        raise ValueError(f"expected a JSON object: {path}")
    return value


def with_identity(value: dict[str, Any]) -> dict[str, Any]:
    result = dict(value)
    content = {key: item for key, item in result.items() if key != "manifest_id"}
    result["manifest_id"] = (
        "sha256:" + hashlib.sha256(canonical_bytes(content)).hexdigest()
    )
    return result


def chunks(path: pathlib.Path) -> list[dict[str, Any]]:
    result: list[dict[str, Any]] = []
    offset = 0
    with path.open("rb") as source:
        while data := source.read(CHUNK_BYTES):
            result.append(
                {
                    "index": len(result),
                    "byte_offset": offset,
                    "bytes": len(data),
                    "sha256": hashlib.sha256(data).hexdigest(),
                }
            )
            offset += len(data)
    return result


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


def append_locked(path: pathlib.Path, line: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a", encoding="utf-8") as output:
        fcntl.flock(output.fileno(), fcntl.LOCK_EX)
        output.write(line)
        output.flush()
        fcntl.flock(output.fileno(), fcntl.LOCK_UN)


def update_concurrency(path: pathlib.Path, delta: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    lock_path = path.with_name(path.name + ".lock")
    with lock_path.open("a+b") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        if path.exists():
            state = read_json(path)
        else:
            state = {"active": 0, "maximum": 0}
        state["active"] += delta
        if state["active"] < 0:
            raise ValueError("fixture concurrency state underflow")
        state["maximum"] = max(state["maximum"], state["active"])
        path.write_text(
            json.dumps(state, sort_keys=True, indent=2) + "\n", encoding="utf-8"
        )
        fcntl.flock(lock.fileno(), fcntl.LOCK_UN)


@contextlib.contextmanager
def tracked_provider() -> Iterator[None]:
    configured = os.environ.get("QSHELL_PROVIDER_CONCURRENCY_STATE")
    state_path = pathlib.Path(configured) if configured else None
    if state_path is not None:
        update_concurrency(state_path, 1)
    try:
        delay_ms = int(os.environ.get("QSHELL_PROVIDER_DELAY_MS", "0"))
        if delay_ms > 0:
            time.sleep(delay_ms / 1000)
        yield
    finally:
        if state_path is not None:
            update_concurrency(state_path, -1)


def claim_failure(stage: str) -> bool:
    if os.environ.get("QSHELL_PROVIDER_FAIL_ONCE_STAGE") != stage:
        return False
    configured = os.environ.get("QSHELL_PROVIDER_FAIL_STATE")
    if not configured:
        return False
    marker = pathlib.Path(configured)
    try:
        descriptor = os.open(marker, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    except FileExistsError:
        return False
    with os.fdopen(descriptor, "w", encoding="utf-8") as output:
        output.write(stage + "\n")
    return True


def upstream_bindings(args: argparse.Namespace) -> list[dict[str, Any]]:
    paths: list[tuple[str, pathlib.Path | None]] = []
    if args.stage in ("reference", "decoder-results"):
        paths.append(("stim", args.stim_manifest))
    if args.stage == "decoder-results":
        paths.append(("reference", args.reference_manifest))
    result: list[dict[str, Any]] = []
    for stage, path in paths:
        if path is None:
            raise ValueError(f"{args.stage} provider has no {stage} manifest")
        manifest = read_json(path)
        result.append(
            {
                "stage": stage,
                "manifest_id": manifest["manifest_id"],
                "manifest_sha256": sha256_file(path),
            }
        )
    return result


def record_value(
    stage: str,
    request: dict[str, Any],
    upstream: list[dict[str, Any]],
    index: int,
) -> dict[str, Any]:
    identity = {
        "stage": stage,
        "request_id": request["request_id"],
        "shard_id": request["shard"]["shard_id"],
        "seed": request["shard"]["seed"],
        "shot_index": index,
        "upstream": upstream,
    }
    return {
        "record_id": "sha256:" + hashlib.sha256(canonical_bytes(identity)).hexdigest(),
        "shard_id": request["shard"]["shard_id"],
        "shot_index": index,
        "stage": stage,
    }


def write_records(
    path: pathlib.Path,
    stage: str,
    request: dict[str, Any],
    upstream: list[dict[str, Any]],
    count: int,
) -> None:
    with path.open("wb") as output:
        for index in range(count):
            output.write(canonical_bytes(record_value(stage, request, upstream, index)))
            output.write(b"\n")


def main(argv: Iterable[str] = sys.argv[1:]) -> int:
    args = parse_args(argv)
    request = read_json(args.request)
    if request.get("format") != FORMAT or request.get("provider_protocol") != PROTOCOL:
        raise ValueError("fixture received an unsupported request format")
    shard = request["shard"]
    shard_id = shard["shard_id"]
    log_path = os.environ.get("QSHELL_PROVIDER_LOG")
    if log_path:
        append_locked(pathlib.Path(log_path), f"{shard_id} {args.stage}\n")

    with tracked_provider():
        if args.output.exists():
            raise ValueError("provider output must not already exist")
        args.output.mkdir(parents=True)
        upstream = upstream_bindings(args)
        records_path = args.output / "records.jsonl"
        if claim_failure(args.stage):
            write_records(
                records_path,
                args.stage,
                request,
                upstream,
                min(2, shard["shots"]),
            )
            return 23

        write_records(records_path, args.stage, request, upstream, shard["shots"])
        payload = hashlib.sha256(
            canonical_bytes(
                {
                    "stage": args.stage,
                    "request_id": request["request_id"],
                    "upstream": upstream,
                }
            )
        ).digest()
        payload_path = args.output / "payload.bin"
        payload_path.write_bytes(payload)
        stream_chunks = chunks(records_path)
        manifest = with_identity(
            {
                "$schema": SCHEMA_ID,
                "schema": SCHEMA,
                "format": FORMAT,
                "manifest_id": "pending",
                "protocol": PROTOCOL,
                "stage": args.stage,
                "request": {
                    "request_id": request["request_id"],
                    "sha256": sha256_file(args.request),
                },
                "shard": shard,
                "upstream": upstream,
                "streams": [
                    {
                        "name": "records",
                        "record_kind": RECORD_KINDS[args.stage],
                        "encoding": "application/x-ndjson",
                        "path": records_path.name,
                        "record_count": shard["shots"],
                        "bytes": records_path.stat().st_size,
                        "sha256": sha256_file(records_path),
                        "integrity_chunk_bytes": CHUNK_BYTES,
                        "chunks": stream_chunks,
                    }
                ],
                "artifacts": [
                    {
                        "name": "fixture-payload",
                        "media_type": "application/octet-stream",
                        "path": payload_path.name,
                        "bytes": len(payload),
                        "sha256": sha256_file(payload_path),
                    }
                ],
                "hardware_timing": {"included": False},
            }
        )
        (args.output / "manifest.json").write_text(
            json.dumps(manifest, sort_keys=True, indent=2) + "\n",
            encoding="utf-8",
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
