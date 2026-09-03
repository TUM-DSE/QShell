#!/usr/bin/env python3
"""Bounded-memory writers and validators for fixed-record evaluation streams."""

from __future__ import annotations

import hashlib
import pathlib
from collections.abc import Iterator
from typing import Any, BinaryIO

STREAM_BATCH_ROWS = 4096
HASH_READ_BYTES = 1024 * 1024


class FixedRecordWriter:
    """Write one fixed-width stream while recording whole-file and chunk hashes."""

    def __init__(
        self,
        path: pathlib.Path,
        *,
        row_bytes: int,
        chunk_rows: int = STREAM_BATCH_ROWS,
    ) -> None:
        if row_bytes < 1 or chunk_rows < 1:
            raise ValueError("stream row_bytes and chunk_rows must be positive")
        path.parent.mkdir(parents=True, exist_ok=True)
        self._file: BinaryIO = path.open("wb")
        self._row_bytes = row_bytes
        self._chunk_rows = chunk_rows
        self._whole_hash = hashlib.sha256()
        self._chunk_hash = hashlib.sha256()
        self._rows = 0
        self._bytes = 0
        self._chunk_rows_written = 0
        self._chunks: list[dict[str, Any]] = []
        self._closed = False

    def write_rows(self, data: bytes | bytearray | memoryview) -> None:
        view = memoryview(data).cast("B")
        if len(view) % self._row_bytes:
            raise ValueError("stream write is not a whole number of records")
        position = 0
        while position < len(view):
            available_rows = (len(view) - position) // self._row_bytes
            take_rows = min(available_rows, self._chunk_rows - self._chunk_rows_written)
            take_bytes = take_rows * self._row_bytes
            part = view[position : position + take_bytes]
            self._file.write(part)
            self._whole_hash.update(part)
            self._chunk_hash.update(part)
            self._rows += take_rows
            self._bytes += take_bytes
            self._chunk_rows_written += take_rows
            position += take_bytes
            if self._chunk_rows_written == self._chunk_rows:
                self._finish_chunk()

    def _finish_chunk(self) -> None:
        if self._chunk_rows_written == 0:
            return
        chunk_bytes = self._chunk_rows_written * self._row_bytes
        self._chunks.append(
            {
                "index": len(self._chunks),
                "row_offset": self._rows - self._chunk_rows_written,
                "rows": self._chunk_rows_written,
                "byte_offset": self._bytes - chunk_bytes,
                "bytes": chunk_bytes,
                "sha256": self._chunk_hash.hexdigest(),
            }
        )
        self._chunk_rows_written = 0
        self._chunk_hash = hashlib.sha256()

    def finish(self) -> dict[str, Any]:
        if self._closed:
            raise ValueError("stream writer is already closed")
        self._finish_chunk()
        self._file.close()
        self._closed = True
        return {
            "rows": self._rows,
            "row_bytes": self._row_bytes,
            "bytes": self._bytes,
            "sha256": self._whole_hash.hexdigest(),
            "chunk_rows": self._chunk_rows,
            "chunks": self._chunks,
        }

    def __enter__(self) -> FixedRecordWriter:
        return self

    def __exit__(self, exc_type: object, exc: object, traceback: object) -> None:
        if not self._closed:
            self._file.close()
            self._closed = True


def iter_fixed_batches(
    path: pathlib.Path,
    *,
    row_bytes: int,
    rows: int,
    batch_rows: int = STREAM_BATCH_ROWS,
) -> Iterator[tuple[int, bytes]]:
    """Yield exact fixed-row batches without reading the complete artifact."""

    if row_bytes < 1 or rows < 0 or batch_rows < 1:
        raise ValueError("invalid fixed-record stream dimensions")
    with path.open("rb") as source:
        row_offset = 0
        while row_offset < rows:
            count = min(batch_rows, rows - row_offset)
            expected = count * row_bytes
            data = source.read(expected)
            if len(data) != expected:
                raise ValueError(
                    "fixed-record stream ended before its declared row count"
                )
            yield row_offset, data
            row_offset += count
        if source.read(1):
            raise ValueError("fixed-record stream exceeds its declared row count")


def validate_fixed_stream(path: pathlib.Path, descriptor: dict[str, Any]) -> None:
    """Validate exact stream dimensions and hashes with bounded reads."""

    if path.is_symlink() or not path.is_file():
        raise ValueError("stream artifact is missing or not a regular file")
    rows = descriptor["rows"]
    row_bytes = descriptor["row_bytes"]
    total_bytes = descriptor["bytes"]
    chunk_rows = descriptor["chunk_rows"]
    chunks = descriptor["chunks"]
    if (
        isinstance(rows, bool)
        or not isinstance(rows, int)
        or rows < 1
        or isinstance(row_bytes, bool)
        or not isinstance(row_bytes, int)
        or row_bytes < 1
        or isinstance(total_bytes, bool)
        or not isinstance(total_bytes, int)
        or total_bytes != rows * row_bytes
        or isinstance(chunk_rows, bool)
        or not isinstance(chunk_rows, int)
        or chunk_rows < 1
        or not isinstance(chunks, list)
        or not chunks
    ):
        raise ValueError("fixed-record stream dimensions are inconsistent")

    whole_hash = hashlib.sha256()
    expected_row_offset = 0
    expected_byte_offset = 0
    with path.open("rb") as source:
        for index, chunk in enumerate(chunks):
            expected_rows = min(chunk_rows, rows - expected_row_offset)
            expected_bytes = expected_rows * row_bytes
            if chunk != {
                "index": index,
                "row_offset": expected_row_offset,
                "rows": expected_rows,
                "byte_offset": expected_byte_offset,
                "bytes": expected_bytes,
                "sha256": chunk.get("sha256"),
            }:
                raise ValueError("fixed-record stream chunk layout is noncanonical")
            chunk_hash = hashlib.sha256()
            remaining = expected_bytes
            while remaining:
                data = source.read(min(remaining, HASH_READ_BYTES))
                if not data:
                    raise ValueError("fixed-record stream is truncated")
                whole_hash.update(data)
                chunk_hash.update(data)
                remaining -= len(data)
            if chunk_hash.hexdigest() != chunk["sha256"]:
                raise ValueError("fixed-record stream chunk checksum differs")
            expected_row_offset += expected_rows
            expected_byte_offset += expected_bytes
        if source.read(1):
            raise ValueError("fixed-record stream has undeclared trailing bytes")
    if expected_row_offset != rows or expected_byte_offset != total_bytes:
        raise ValueError("fixed-record stream chunks do not cover the artifact")
    if whole_hash.hexdigest() != descriptor["sha256"]:
        raise ValueError("fixed-record stream checksum differs")


def hash_file(path: pathlib.Path) -> tuple[int, str]:
    """Return exact bytes and SHA-256 using a bounded buffer."""

    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as source:
        while data := source.read(HASH_READ_BYTES):
            size += len(data)
            digest.update(data)
    return size, digest.hexdigest()
