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
| `u280-shell/` | U280 QShell shell `2z9ax6ia…` (Vivado 2023.2) | Table 2 U280 resident shell |
| `v80-shell/` | V80 QShell shell `is4i7q08…` of the d=3 images (Vivado 2025.1) | Table 2 V80 resident shell |
| `v80-helios-d3/` | V80 shell + Helios d=3 circuit-level app `jjrsjx2w…` (Vivado 2025.1) | Table 2 V80 Helios d=3 |
| `v80-microblossom-d3/` | V80 shell + MicroBlossom d=3 host-driven app `3kdmvyrg…` (Vivado 2025.1) | Table 2 V80 MicroBlossom d=3 |
| `u280-helios-d3/` | U280 shell + Helios d=3 circuit-level app `afqzj1l5…` (Vivado 2023.2) | Table 2 U280 Helios d=3 |
| `u280-microblossom-d3/` | U280 shell + MicroBlossom d=3 circuit-level app `5snpi685…` (Vivado 2023.2) | Table 2 U280 MicroBlossom d=3 |

`plot-evaluation` parses these reports (`evaluation/tables.py`), recomputes the Table 2
percentages and the space overhead, and checks that they match the capacity-model inputs in
`reference/capacity_inputs.json`. Each application row is the complete routed design
(`utilization.rpt`, top cell `cyt_top`): shell, resident QShell and one decoder service. Each
resident row is the `inst_external_dynamic_service` cell (`hierarchy.rpt`, `resident.rpt`).

The V80 d=3 images and the V80 shell were rebuilt in December 2026 from the derivations of the
paper's images; their Nix output paths equal the paper's. The U280 d=3 images were rebuilt from
the same sources and flags, but their shell imports a routed reference checkpoint pinned by
SHA-256 that was no longer available. It was rebuilt from the same derivation, and only that
pinned hash differs (rebuilt shell `s2k08vx0…`). The U280 flow does not enforce timing, and the
rebuilt U280 images do not meet it. `v80-d3-report.tcl` and `u280-shell/report.tcl` extract the reports from
the routed checkpoints. No report was behind the paper's values for the V80 resident shell, the
V80 d=3 rows and U280 MicroBlossom d=3. The paper's U280 Helios d=3 value came from the routed
report of image `7nhg03aj…` (SHA-256 `615bbacf…`), which is no longer available. The top-level
README lists where the regenerated values differ from the paper. Two capacity inputs of the
mixed-distance layout in Fig. 6b (Helios d=3 V80 synthesis, MicroBlossom d=3 V80) remain taken
from `reference/capacity_inputs.json`.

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
