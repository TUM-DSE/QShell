#!/usr/bin/env python3
"""Behavioral tests for the deterministic Stim trace boundary."""

from __future__ import annotations

import contextlib
import copy
import io
import json
import pathlib
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "tools/evaluation"))

import generate_stim_trace as trace_generator  # noqa: E402


class StimTraceTest(unittest.TestCase):
    def setUp(self) -> None:
        self.config_path = ROOT / "tests/fixtures/evaluation/stim-memory-config.json"
        self.schema_path = ROOT / "contracts/evaluation-trace-manifest.schema.json"
        self.config = json.loads(self.config_path.read_text(encoding="utf-8"))

    @staticmethod
    def tree_contents(root: pathlib.Path) -> dict[str, bytes]:
        return {
            path.relative_to(root).as_posix(): path.read_bytes()
            for path in sorted(root.rglob("*"))
            if path.is_file()
        }

    def test_frozen_workload_contract_is_rejected_on_drift(self) -> None:
        mutations = []
        wrong_circuit = copy.deepcopy(self.config)
        wrong_circuit["experiment"]["circuit_family"] = "surface_code:rotated_memory_x"
        mutations.append(wrong_circuit)
        unsupported_distance = copy.deepcopy(self.config)
        unsupported_distance["experiment"]["distance"] = 5
        unsupported_distance["experiment"]["rounds"] = 5
        unsupported_distance["evaluation"]["service"]["problem_size"] = 5
        mutations.append(unsupported_distance)
        wrong_rounds = copy.deepcopy(self.config)
        wrong_rounds["experiment"]["rounds"] = 4
        mutations.append(wrong_rounds)
        wrong_noise = copy.deepcopy(self.config)
        wrong_noise["experiment"]["noise"]["before_measure_flip_probability"] = 0.002
        mutations.append(wrong_noise)
        wrong_deadline = copy.deepcopy(self.config)
        wrong_deadline["trace"]["patches"][0]["events"][0]["deadline_ns"] = 999
        mutations.append(wrong_deadline)

        for mutation in mutations:
            with self.subTest(mutation=mutation):
                with self.assertRaises(ValueError):
                    trace_generator.validate_config(mutation)

    def test_cli_reports_invalid_input_without_a_traceback(self) -> None:
        invalid = copy.deepcopy(self.config)
        invalid["experiment"]["rounds"] = 2
        with tempfile.TemporaryDirectory() as temporary:
            temporary_path = pathlib.Path(temporary)
            config_path = temporary_path / "invalid.json"
            config_path.write_text(json.dumps(invalid), encoding="utf-8")
            diagnostics = io.StringIO()
            with contextlib.redirect_stderr(diagnostics):
                return_code = trace_generator.main(
                    [
                        "generate",
                        "--config",
                        str(config_path),
                        "--output",
                        str(temporary_path / "corpus"),
                    ]
                )
            self.assertEqual(return_code, 1)
            self.assertIn("rounds must equal distance", diagnostics.getvalue())
            self.assertNotIn("Traceback", diagnostics.getvalue())

    def test_d3_generation_is_deterministic_and_self_validating(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            temporary_path = pathlib.Path(temporary)
            first = temporary_path / "first"
            second = temporary_path / "second"
            trace_generator.generate(self.config_path, first)
            trace_generator.generate(self.config_path, second)
            self.assertEqual(self.tree_contents(first), self.tree_contents(second))

            trace_generator.validate_manifest(
                first / "manifest.json",
                self.schema_path,
                trace_generator.stim.__version__,
            )
            manifest = json.loads((first / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["experiment"]["distance"], 3)
            self.assertEqual(manifest["experiment"]["rounds"], 3)
            self.assertEqual(manifest["sampling"]["total_shots"], 8)
            self.assertEqual(len(manifest["events"]), 8)
            self.assertTrue(
                all(
                    event["deadline_ns"] - event["arrival_ns"] == 1000
                    for event in manifest["events"]
                )
            )

            detector_path = first / "artifacts/shard-0000.detectors.b8"
            detector_data = bytearray(detector_path.read_bytes())
            detector_data[0] ^= 1
            detector_path.write_bytes(detector_data)
            with self.assertRaises(ValueError):
                trace_generator.validate_manifest(
                    first / "manifest.json",
                    self.schema_path,
                    trace_generator.stim.__version__,
                )

    def test_d9_uses_one_nine_round_shot_per_event(self) -> None:
        d9 = copy.deepcopy(self.config)
        d9["experiment"]["distance"] = 9
        d9["experiment"]["rounds"] = 9
        d9["evaluation"]["name"] = "stim-rotated-memory-z-d9-small"
        d9["evaluation"]["service"]["service_name"] = "stim-opaque-d9"
        d9["evaluation"]["service"]["problem_size"] = 9

        with tempfile.TemporaryDirectory() as temporary:
            temporary_path = pathlib.Path(temporary)
            config_path = temporary_path / "config.json"
            output = temporary_path / "corpus"
            config_path.write_text(json.dumps(d9), encoding="utf-8")
            trace_generator.generate(config_path, output)
            trace_generator.validate_manifest(
                output / "manifest.json",
                self.schema_path,
                trace_generator.stim.__version__,
            )
            manifest = json.loads(
                (output / "manifest.json").read_text(encoding="utf-8")
            )
            self.assertEqual(manifest["experiment"]["distance"], 9)
            self.assertEqual(manifest["experiment"]["rounds"], 9)
            self.assertEqual(
                manifest["workload_contract"]["stim_rounds_per_work_unit"], 9
            )
            self.assertEqual(
                len(manifest["events"]), manifest["sampling"]["total_shots"]
            )
            self.assertGreater(manifest["dimensions"]["detector_bytes_per_shot"], 3)


if __name__ == "__main__":
    unittest.main()
