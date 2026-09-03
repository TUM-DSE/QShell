#!/usr/bin/env python3
"""Bounded readers and writers for immutable QShell NDJSON row streams."""

from __future__ import annotations

import hashlib
import json
import pathlib
from collections.abc import Iterable, Iterator, Mapping
from typing import Any

STREAM_ENCODING = "application/x-ndjson"
INTEGRITY_CHUNK_BYTES = 1024 * 1024
MAX_RECORD_BYTES = 1024 * 1024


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


def canonical_bytes(value: Any) -> bytes:
    return json.dumps(
        value,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=True,
        allow_nan=False,
    ).encode("utf-8")


def sha256_file(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(INTEGRITY_CHUNK_BYTES), b""):
            digest.update(block)
    return digest.hexdigest()


def normalized_relative_path(value: Any, subject: str) -> pathlib.PurePosixPath:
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


def _require_uint(value: Any, subject: str, minimum: int = 0) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < minimum:
        raise ValueError(f"{subject} must be an integer >= {minimum}")
    return value


def verify_stream(
    manifest_path: pathlib.Path,
    descriptor: Mapping[str, Any],
    expected_kind: str,
    subject: str,
) -> pathlib.Path:
    if descriptor.get("encoding") != STREAM_ENCODING:
        raise ValueError(f"{subject} uses an unsupported row encoding")
    if descriptor.get("record_kind") != expected_kind:
        raise ValueError(f"{subject} has the wrong record kind")
    if descriptor.get("integrity_chunk_bytes") != INTEGRITY_CHUNK_BYTES:
        raise ValueError(f"{subject} has an unsupported integrity chunk size")
    relative = normalized_relative_path(descriptor.get("path"), f"{subject} path")
    path = regular_child(manifest_path.parent, relative, subject)
    expected_bytes = _require_uint(descriptor.get("bytes"), f"{subject} bytes", 1)
    expected_records = _require_uint(
        descriptor.get("record_count"), f"{subject} record count", 1
    )
    if path.stat().st_size != expected_bytes:
        raise ValueError(f"{subject} byte count differs")

    chunks = descriptor.get("chunks")
    if not isinstance(chunks, list) or not chunks:
        raise ValueError(f"{subject} must declare integrity chunks")
    whole_digest = hashlib.sha256()
    byte_offset = 0
    with path.open("rb") as source:
        for expected_index, chunk in enumerate(chunks):
            if not isinstance(chunk, dict):
                raise ValueError(f"{subject} contains a non-object integrity chunk")
            if chunk.get("index") != expected_index:
                raise ValueError(
                    f"{subject} integrity chunk indices are not contiguous"
                )
            if chunk.get("byte_offset") != byte_offset:
                raise ValueError(
                    f"{subject} integrity chunk offsets are not contiguous"
                )
            chunk_bytes = _require_uint(
                chunk.get("bytes"), f"{subject} integrity chunk bytes", 1
            )
            if chunk_bytes > INTEGRITY_CHUNK_BYTES:
                raise ValueError(f"{subject} integrity chunk exceeds the byte bound")
            if (
                expected_index + 1 < len(chunks)
                and chunk_bytes != INTEGRITY_CHUNK_BYTES
            ):
                raise ValueError(f"{subject} has a short non-final integrity chunk")
            data = source.read(chunk_bytes)
            if len(data) != chunk_bytes:
                raise ValueError(f"{subject} integrity chunks exceed the file")
            digest = hashlib.sha256(data).hexdigest()
            if digest != chunk.get("sha256"):
                raise ValueError(f"{subject} integrity chunk checksum differs")
            whole_digest.update(data)
            byte_offset += chunk_bytes
        if source.read(1):
            raise ValueError(f"{subject} integrity chunks do not cover the file")
    if byte_offset != expected_bytes:
        raise ValueError(f"{subject} integrity chunk byte count differs")
    if whole_digest.hexdigest() != descriptor.get("sha256"):
        raise ValueError(f"{subject} checksum differs")
    if expected_records > expected_bytes:
        raise ValueError(f"{subject} record count exceeds its byte count")
    return path


def iter_stream_records(
    manifest_path: pathlib.Path,
    streams: Any,
    expected_kind: str,
    subject: str,
) -> Iterator[dict[str, Any]]:
    if not isinstance(streams, list) or not streams:
        raise ValueError(f"{subject} must contain row streams")
    seen_names: set[str] = set()
    seen_paths: set[str] = set()
    total_records = 0
    for stream_index, descriptor in enumerate(streams):
        if not isinstance(descriptor, dict):
            raise ValueError(f"{subject} contains a non-object row stream")
        name = descriptor.get("name")
        path_text = descriptor.get("path")
        if name in seen_names or path_text in seen_paths:
            raise ValueError(f"{subject} row stream names and paths must be unique")
        seen_names.add(name)
        seen_paths.add(path_text)
        stream_subject = f"{subject} stream {name!r}"
        path = verify_stream(manifest_path, descriptor, expected_kind, stream_subject)
        record_count = 0
        with path.open("rb") as source:
            while True:
                line = source.readline(MAX_RECORD_BYTES + 2)
                if not line:
                    break
                if len(line) > MAX_RECORD_BYTES + 1 or not line.endswith(b"\n"):
                    raise ValueError(
                        f"{stream_subject} contains an unterminated or oversized record"
                    )
                if line in {b"\n", b"\r\n"}:
                    raise ValueError(f"{stream_subject} contains an empty record")
                try:
                    record = json.loads(
                        line[:-1].decode("utf-8"),
                        object_pairs_hook=_reject_duplicate_keys,
                        parse_constant=_reject_nonfinite,
                    )
                except (
                    UnicodeError,
                    json.JSONDecodeError,
                    DuplicateKeyError,
                    ValueError,
                ) as error:
                    raise ValueError(
                        f"failed to read {stream_subject} record {record_count}: {error}"
                    ) from error
                if not isinstance(record, dict):
                    raise ValueError(f"{stream_subject} contains a non-object record")
                if line != canonical_bytes(record) + b"\n":
                    raise ValueError(
                        f"{stream_subject} record {record_count} is not canonical NDJSON"
                    )
                record_count += 1
                total_records += 1
                yield record
        if record_count != descriptor["record_count"]:
            raise ValueError(f"{stream_subject} record count differs")
    if total_records == 0:
        raise ValueError(f"{subject} has no records")


def stream_paths(
    manifest_path: pathlib.Path, streams: Any, expected_kind: str, subject: str
) -> list[pathlib.Path]:
    if not isinstance(streams, list):
        raise ValueError(f"{subject} must contain row streams")
    return [
        verify_stream(
            manifest_path,
            descriptor,
            expected_kind,
            f"{subject} stream {descriptor.get('name')!r}",
        )
        for descriptor in streams
    ]


def write_stream(
    root: pathlib.Path,
    relative_path: pathlib.PurePosixPath,
    records: Iterable[dict[str, Any]],
    name: str,
    record_kind: str,
) -> dict[str, Any]:
    destination = root.joinpath(*relative_path.parts)
    destination.parent.mkdir(parents=True, exist_ok=True)
    record_count = 0
    with destination.open("xb") as output:
        for record in records:
            data = canonical_bytes(record) + b"\n"
            if len(data) > MAX_RECORD_BYTES + 1:
                raise ValueError("NDJSON record exceeds the byte bound")
            output.write(data)
            record_count += 1
    if record_count == 0:
        destination.unlink()
        raise ValueError("row stream must contain at least one record")

    chunks: list[dict[str, Any]] = []
    whole_digest = hashlib.sha256()
    byte_offset = 0
    with destination.open("rb") as source:
        for index, data in enumerate(
            iter(lambda: source.read(INTEGRITY_CHUNK_BYTES), b"")
        ):
            whole_digest.update(data)
            chunks.append(
                {
                    "index": index,
                    "byte_offset": byte_offset,
                    "bytes": len(data),
                    "sha256": hashlib.sha256(data).hexdigest(),
                }
            )
            byte_offset += len(data)
    return {
        "name": name,
        "record_kind": record_kind,
        "encoding": STREAM_ENCODING,
        "path": relative_path.as_posix(),
        "record_count": record_count,
        "bytes": byte_offset,
        "sha256": whole_digest.hexdigest(),
        "integrity_chunk_bytes": INTEGRITY_CHUNK_BYTES,
        "chunks": chunks,
    }
