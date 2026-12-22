# Material for inspection

The evaluator does not rerun the items below. They are shipped so that reviewers can
check where the corresponding paper numbers come from. `SHA256SUMS` lists every file in this
directory.

## `implementation-reports/` — Table 2, §7.3 space overhead, Fig. 6 inputs

Vivado `report_utilization` output of routed images (regenerating them needs Vivado and
hours of implementation per image):

| Directory | Image | Used for |
|---|---|---|
| `v80-helios-d9/` | V80 shell + Helios d=9 circuit-level app (`recurrence-group-locality`, Vivado 2025.1) | Table 2 V80 Helios d=9; capacity inputs (shared shell, resident QShell, adapter, Helios app); 1.8 pp |
| `v80-microblossom-d9/` | V80 shell + MicroBlossom d=9 host-driven app (micro-blossom `aba2ba6`, Vivado 2025.1) | Table 2 V80 MicroBlossom d=9; MicroBlossom app footprint; 1.8 pp |
| `u280-shell/` | U280 QShell shell (Vivado 2023.2) | Table 2 U280 resident shell |

`plot-evaluation` parses these reports (`evaluation/tables.py`), recomputes the Table 2
percentages and the space overhead, and checks that they match the capacity-model inputs in
`reference/capacity_inputs.json`. Three inputs have no shipped report: the Helios d=3 (V80
synthesis) and MicroBlossom d=3 (V80) application footprints of the mixed-distance layout in
Fig. 6b, and the U280 Helios d=3 row of Table 2. Their values are taken from
`reference/capacity_inputs.json` and the paper.

## `latency-simulation/` — Fig. 7 and the 44 ns / 24 ns adapter latency (§7.3, App. D)

Matched native-versus-wrapped RTL simulations from the submission. Helios used Vivado XSim
(2023.2 for U280, 2025.1 for V80) with `helios-tb.sv` and `helios-sim.tcl`; MicroBlossom used
Verilator with the Rust primal through `micro-bridge.cpp`. `figure7_final_results.json`
(identical to `reference/figure7_latency.json`) holds the cycle counts that
`plot-evaluation` draws as Fig. 7. The two MicroBlossom V80-R5 bars of the submitted Fig. 7 come
from `r5-interface/`: Verilator simulations of the R5 service interface (provider and
accelerator RTL driven by the production C service and Rust primal compiled for the host; no
ARM instructions execute), summarized in `reference/figure7_r5_latency.json`. Per-lane directories hold the simulator logs
(`samples.log.xz` for XSim, `*-N.log` for the three repetitions of each MicroBlossom case),
tool versions and source hashes. `collect.py` validated the logs and produced the JSON.

## `hardware-v80/` — V80 hardware latency records (ASPLOS'27 rebuttal)

Not part of the submitted paper. Measured on a V80 with the QShell fast-path shell and the
Helios d=9 application, `RESULTS.md` summarizes them. The Helios hardware source of the
measured application is helios-coyote `37600d6`, built against QShell `0b5c69f` (this
branch's history). Included here: replay and comparison tools (`tools/`), run scripts and
per-run summaries (`hw-runs/`), and the Verilator bench that matched all 200,000 hardware
corrections bit for bit (`circuit-sim/`). The raw per-shot records (≈1.8 GB uncompressed) are
distributed separately as `qshell-v80-hardware-records.tar.zst` (162 MiB): `RECORDS.sha256`
holds the archive's SHA-256 and `RECORDS-SHA256SUMS` the SHA-256 of every file in it.
