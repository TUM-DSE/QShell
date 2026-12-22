# QShell artifact evaluation

This directory is the evaluation artifact for *QShell* (ASPLOS'27). It reruns the paper's
RTL-simulation experiments and models and redraws the paper figures:

| Paper | What the artifact does |
|---|---|
| Fig. 8, §7.4 (logical error rate under load) | Generates the SI1000 syndrome sets with Stim 1.16 and qLDPC 0.3.3, decodes all 350,000 shots with the Verilator model of Helios d=9, runs the workload model |
| Fig. 9, §7.5 (p99 latency, backlog) | Runs the queueing model on the decoded shots' kernel cycle counts |
| Fig. 6, §7.2 (capacity) | Runs the capacity model; its stream counts come from Fig. 9 |
| Table 2 (all rows), §7.3 space overhead | Recomputes them from the shipped Vivado implementation reports |
| Fig. 7, §7.3 latency | Simulates the native and QShell versions of each decoder in Verilator (`evaluate-latency`) and draws the eight bars |
| Table 3, §7.6 (reuse, route installation) | Runs the host runtime against the resident-shell RTL and reports the parts that need no board (`evaluate-automation`); the paper's times include PCIe round trips |
| Fig. 1 | Draws the values stated in the paper (not rerun, see below) |

Everything runs in Docker on one x86-64 Linux host. No FPGA and no Vivado are needed.

## Requirements

- Docker on x86-64 Linux.
- Disk: the image is a 0.4 GB download and 1.2 GB unpacked; a full run writes 0.6 GB.
- Time: the smoke test takes about a minute on 16 cores. A full campaign takes about
  18 CPU-hours (28 minutes with 40 parallel simulators); the RTL simulation runs one
  simulator per core.

## Get the Docker image

```bash
export IMAGE=taugoust/qshell-artifact
docker pull "$IMAGE"           # or: docker load < qshell-artifact.tar.gz
mkdir -p runs
docker run --rm -it -v "$PWD/runs:/artifacts" "$IMAGE"

# Inside the container
evaluate-rtl --help
evaluate-latency --help
evaluate-automation --help
plot-evaluation --help
```

The container writes all results below `/artifacts`, i.e. `runs/` on the host. If Docker
runs as root, the files belong to root; add `--user "$(id -u):$(id -g)"` to keep them yours.

## Smoke test (a few minutes)

```bash
docker run --rm -v "$PWD/runs:/artifacts" "$IMAGE" \
  evaluate-rtl --output /artifacts/smoke --limit 100
docker run --rm -v "$PWD/runs:/artifacts" "$IMAGE" \
  plot-evaluation --input /artifacts/smoke
```

The first command decodes the zero syndrome, all 1,945 elementary errors of the d=9 graph and
100 sampled shots per error rate. It exits zero after every shot returned a correction that
reproduces its syndrome. The second runs the models on these shots and draws all figures.
Numbers from 100 shots are not meaningful; `results/comparison.md` only compares the
report-derived values and the capacity model with the paper.

## Full evaluation

Decode all syndrome sets (seven physical error rates, 50,000 shots each):

```bash
docker run --rm -v "$PWD/runs:/artifacts" "$IMAGE" \
  evaluate-rtl --output /artifacts/evaluation-001
```

Simulate the Fig. 7 latency benches (eight lanes, 45 simulations, under a minute):

```bash
docker run --rm -v "$PWD/runs:/artifacts" "$IMAGE" \
  evaluate-latency --output /artifacts/evaluation-001
```

Measure the Table 3 deployment steps without a board (a few seconds):

```bash
docker run --rm -v "$PWD/runs:/artifacts" "$IMAGE" \
  evaluate-automation --output /artifacts/evaluation-001
```

Then run the models and draw the figures:

```bash
docker run --rm -v "$PWD/runs:/artifacts" "$IMAGE" \
  plot-evaluation --input /artifacts/evaluation-001
```

`evaluate-rtl` can be interrupted and rerun with the same `--output`; finished shards are
kept. Options: `--p RATE` (repeatable) selects error rates, `--limit N` sets the shots per
rate, `--jobs N` the number of parallel simulators.

## Expected results

`evaluate-rtl` fails if a simulation fails, times out, or returns a correction that does not
reproduce its shot's syndrome. It first decodes the zero syndrome and all 1,945 elementary
errors of the d=9 decoding graph. For each error rate `rtl/p<rate>/` holds the syndrome set
(`corpus/`), the predicted observables, the per-shot kernel cycle counters and `score.json`.

`plot-evaluation` writes `results/` (model outputs as JSON) and `figures/`:

| Figure | File | Source |
|---|---|---|
| Fig. 1 | `motivation_gap.pdf` | values stated in the paper |
| Fig. 6 | `capacity_overview.pdf` | capacity model + Fig. 9 model |
| Fig. 7 | `qshell_latency_breakdown.pdf` | `evaluate-latency` results (the submitted measurements if absent) |
| Fig. 8 | `logical_error_rate.pdf` | RTL results + workload model |
| Fig. 9 | `routing_fallback.pdf` | RTL kernel counters + queueing model |

`results/comparison.md` compares every regenerated value with the data behind the paper
(LER and drop counts per policy and load, p99 latency and backlog, Table 2 percentages,
capacity numbers). The syndrome sets are deterministic, so a full run reproduces the paper's
numbers exactly: the syndrome-set hashes, all failure and drop counts, p99 latencies and
backlogs. The main values:

- Fig. 8b, p = 5·10⁻³: Static Helios has optimal LER (0.1628) up to 16 logical qubits,
  QShell up to 160 and nearly so at 192 (0.16316), i.e. 12× more qubits.
- Fig. 9: at 192 qubits the p99 latency is 8.7 µs with QShell vs. 7.0 ms for Static;
  at 64 qubits Static leaves 4251 jobs unfinished, QShell 0.
- Fig. 6: ten Helios d=9 services use 50.9 % of V80 LUTs (MicroBlossom 66.4 %); the mixed
  layout fits 8 of 10 services; 16 / 160 / ≈192 streams.
- Fig. 7: `latency/comparison.md` lists the native and QShell cycle counts of every case; all
  28 values equal the submitted ones. Helios d=9 takes 377 → 388 cycles (+44 ns), Helios d=3
  138 → 144 (+24 ns), MicroBlossom d=3 125 → 178, d=9 193 → 234, V80-R5 d=3 1056 → 1188 and
  d=9 4998 → 5124. `evaluate-latency` fails if a correction is wrong or the repetitions
  disagree. See `latency/README.md` for the benches.

- Table 2: `results/comparison.md` lists all eight rows. Three equal the paper (U280 resident
  shell, V80 Helios d=9, V80 MicroBlossom d=9). The other five differ. Four of them had no
  implementation report behind the paper's values. The U280 Helios d=3 value came from a report
  that was lost, and the rebuilt image uses 107 more LUTs (182,489). These five images were
  rebuilt in December 2026 (see `inspection/README.md`):

  | Row (LUT / FF / BRAM %) | Paper | Reports |
  |---|---|---|
  | U280 Helios d=3 | 14.00 / 9.56 / 14.53 | 14.01 / 9.56 / 14.53 |
  | U280 MicroBlossom d=3 | 16.8 / 10.2 / 8.4 | 14.14 / 9.44 / 14.66 |
  | V80 resident shell | 1.70 / 0.80 / 2.50 | 1.81 / 0.83 / 2.69 |
  | V80 Helios d=3 | 5.2 / 4.1 / 3.8 | 4.62 / 3.62 / 4.00 |
  | V80 MicroBlossom d=3 | 7.6 / 4.8 / 4.2 | 4.68 / 3.55 / 4.06 |

- Table 3: `automation/comparison.md` lists, for reusing a running service (paper 7 µs) and
  installing a route (paper 4 µs), the host software time on the evaluator's machine (about
  4.5 µs and 1.4 µs on our build host), the ioctls and MMIO accesses a board would perform
  (24 ioctls with 44 reads for a reuse, 12 with 22 reads for a route) and the shell processing
  time (360 ns and 248 ns). It does not reproduce the paper's times. See `automation/README.md`.

`metadata/evaluate-rtl.json` and `metadata/plot-evaluation.json` record the tool revisions
and the SHA-256 of every consumed syndrome set, result and figure.

## What is not rerun

- **V80 hardware latency.** The camera-ready version adds adapter latencies measured on a V80.
  Their scripts and summaries are in `inspection/hardware-v80/`, the raw records in the
  separately archived `qshell-v80-hardware-records.tar.zst`. The submitted Fig. 7 simulation
  logs are in `inspection/latency-simulation/`; the paper ran the Helios benches in Vivado
  XSim, and `evaluate-latency` runs the same benches in Verilator with the same cycle counts.
- **FPGA images and implementation reports** are not rebuilt (Vivado, hours per image).
  The reports behind Table 2 and the capacity model are in `inspection/implementation-reports/`.
- **Table 3 times** need a board: they include the PCIe round trips of every control
  command. `evaluate-automation` measures the rest.
- **Fig. 1** is drawn from the values stated in the paper (`reference/stated_values.json`).

## Layout

| Path | Contents |
|---|---|
| `evaluation/` | commands, workload/capacity models, plotting, unit tests |
| `helios/` | finite-memory patch to Helios, Verilator bench, its description |
| `latency/` | Fig. 7 latency benches (`evaluate-latency`) |
| `automation/` | Table 3 bench: host runtime against the resident-shell RTL (`evaluate-automation`) |
| `python/` | Python dependencies (`uv.lock` pins Stim, qLDPC, PyMatching, Matplotlib) |
| `reference/` | data behind the paper figures, used for the comparison |
| `inspection/` | implementation reports, latency simulations, hardware records (`SHA256SUMS`) |
| `nix/`, `flake.nix`, `flake.lock` | build of the tools and the image; pins Helios, MicroBlossom, the toolchain |

## Building the image (maintainers)

The image is built with Nix; evaluators do not need Nix.

```bash
cd artifact
nix build .#image            # result: Docker archive taugoust/qshell-artifact
docker load < result
nix flake check              # model tests, latency and automation benches, RTL elementary-error gate
```

The Helios input is pinned to helios-coyote `be01905`; `helios/finite-memory.patch` adds the
finite-memory decoding graph (closed initial temporal boundary and circuit-level hook edges,
`helios/finite-memory.md`) used in the evaluation. The patched RTL is only used in simulation.

## License

BSD 3-Clause, see `../LICENSE`. Bundled components retain their upstream licenses.
