"""Shared constants and helpers of the artifact commands."""

from __future__ import annotations

import datetime
import hashlib
import json
import os
from pathlib import Path
import platform

RATES = ("0.0001", "0.0003", "0.001", "0.002", "0.003", "0.005", "0.01")
# Seeds of the paper's syndrome sets (one per rate, in the order above).
SEEDS = {p: 2026090900 + i for i, p in enumerate(RATES)}
SHOTS = 50000


def share() -> Path:
    return Path(os.environ.get("QSHELL_ARTIFACT_SHARE", Path(__file__).resolve().parent.parent))


def helios_sim() -> str:
    return os.environ.get("QSHELL_HELIOS_SIM", "helios-finite-memory-sim")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def write_json(path: Path, value: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")
    temporary.replace(path)


def provenance() -> dict:
    path = os.environ.get("QSHELL_ARTIFACT_PROVENANCE")
    return json.loads(Path(path).read_text()) if path else {"qshell": "unpackaged"}


def file_hashes(root: Path, patterns: tuple[str, ...]) -> dict[str, str]:
    files = sorted({f for pattern in patterns for f in root.glob(pattern) if f.is_file()})
    return {str(f.relative_to(root)): sha256(f) for f in files}


def write_metadata(output: Path, command: str, details: dict) -> Path:
    """Record the command, toolchain provenance and SHA-256 of consumed/produced files."""
    record = {
        "command": command,
        "finished_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
        "host": {"machine": platform.machine(), "cpus": os.cpu_count()},
        "provenance": provenance(),
        **details,
        "sha256": file_hashes(output, (
            "rtl/p*/corpus/inputs/manifest.json", "rtl/p*/corpus/truth/manifest.json",
            "rtl/p*/predictions.json", "rtl/p*/kernel_cycles.json", "rtl/p*/score.json",
            "rtl/elementary-gate/gate.json", "results/*.json", "figures/*.pdf")),
    }
    path = output / "metadata" / f"{command}.json"
    write_json(path, record)
    return path
