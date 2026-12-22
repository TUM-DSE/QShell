"""Measure the parts of the Table 3 deployment steps that need no FPGA.

The paper reports that reusing a running decoder service takes 7 us and installing a
syndrome route takes 4 us. Both are host runtime operations: admission of a request
onto an already loaded service, and control_plane_driver::install_route. On a board,
every control command of these operations crosses PCIe: each control batch is one
Coyote ioctl, and every register read is a non-posted MMIO round trip. Those round
trips cannot be simulated, so this command does not reproduce the two values.

It runs the production QShell host runtime against the Verilator model of the
resident QShell service (automation/) and reports, per operation:

  host software time   wall time spent in the runtime outside the control transport
                       (median over the repetitions; depends on the evaluator's CPU)
  ioctls               control batches, i.e. Coyote ioctls on a board
  MMIO reads, writes   register accesses; every read is a PCIe round trip on a board
  mailbox cycles       resident-shell processing at 250 MHz, doorbell to response

Image loading and decoder contexts have no concrete backend in the runtime; reuse
never loads an image, and the bench uses no-op context backends.

Output (inside --output):
  automation/automation.json   raw bench output
  automation/comparison.md     the components next to the paper's values
  metadata/evaluate-automation.json
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import subprocess

import artifact_common as common

CLOCK_NS = 4
OPCODES = {1: "install_route", 51: "read_route_binding", 53: "initialize_frame_context",
           58: "read_service_binding", 18: "configure_service_scheduler"}
PAPER = {"reuse_running_service": ("Reuse a running service", "reuse_running_service_us"),
         "install_route": ("Install a syndrome route", "install_route_us")}


def bench() -> str:
    path = os.environ.get("QSHELL_AUTOMATION_BENCH")
    if not path:
        raise SystemExit("QSHELL_AUTOMATION_BENCH is not set; run the packaged evaluate-automation")
    return path


def report(result: dict, paper: dict) -> str:
    lines = ["# Table 3 deployment steps: measured components vs. the paper", "",
             "The paper's times include PCIe round trips between the host and the FPGA, which "
             "need a board. The values below are the parts that run without one: host "
             "software time on this machine, the number of ioctls and MMIO accesses a board "
             "would perform, and the resident-shell processing time in RTL simulation.", "",
             "| Operation | Paper | Host software (median) | ioctls | MMIO reads / writes "
             "| Shell processing | Commands |",
             "|---|---:|---:|---:|---:|---:|---|"]
    for key, (label, paper_key) in PAPER.items():
        op = result["operations"][key]
        commands = ", ".join(f"{OPCODES.get(c['opcode'], c['opcode'])} {c['mailbox_cycles']}"
                             for c in op["commands"])
        lines.append(f"| {label} | {paper[paper_key]} µs | {op['host_software_ns_median'] / 1000:.2f} µs "
                     f"| {op['control_batches']} | {op['mmio_reads']} / {op['mmio_writes']} "
                     f"| {op['mailbox_cycles']} cycles ({op['mailbox_cycles'] * CLOCK_NS} ns) "
                     f"| {commands} |")
    lines += ["", "Components of a reuse (driver calls inside the admission):", "",
              "| Driver call | Host software (median) | ioctls | MMIO reads / writes | Shell processing |",
              "|---|---:|---:|---:|---:|"]
    for key, op in result["operations"].items():
        if key in PAPER:
            continue
        lines.append(f"| {key} | {op['host_software_ns_median'] / 1000:.2f} µs | {op['control_batches']} "
                     f"| {op['mmio_reads']} / {op['mmio_writes']} "
                     f"| {op['mailbox_cycles']} cycles |")
    lines += ["", f"Repetitions: {result['repetitions']}. Host software time excludes the "
              "simulated transport and varies with the CPU. Each MMIO read on a board adds one "
              "PCIe round trip, and each ioctl adds a system call."]
    return "\n".join(lines) + "\n"


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(prog="evaluate-automation", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, required=True, help="output directory")
    parser.add_argument("--repetitions", type=int, default=1000,
                        help="admissions to measure (default 1000)")
    args = parser.parse_args(argv)
    out = args.output / "automation"
    out.mkdir(parents=True, exist_ok=True)
    raw = out / "automation.json"
    subprocess.run([bench(), str(raw), str(args.repetitions)], check=True)
    result = json.loads(raw.read_text())
    paper = json.loads((common.share() / "reference" / "stated_values.json").read_text())["table3"]
    text = report(result, paper)
    (out / "comparison.md").write_text(text)
    print(f"  wrote {out / 'comparison.md'}")
    common.write_metadata(args.output, "evaluate-automation",
                          {"repetitions": args.repetitions})
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
