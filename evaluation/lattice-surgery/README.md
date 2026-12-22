# Lattice surgery through MicroBlossom: LER and decode latency

This experiment decodes a small lattice-surgery program, not just a memory experiment. It
reports the logical error rate (LER) of the program's outcomes and the decode latency of the
deployed MicroBlossom service.

## Program

`lattice_surgery.py` builds a Stim circuit that measures Z⊗Z between two distance-3 rotated
surface-code patches A and B by lattice surgery:

1. 3 memory rounds of both patches;
2. merge: the bridge row between the patches starts in |+>, and the merged (7×3) patch is
   measured for 3 rounds (d rounds);
3. split: the bridge is measured in X; then 3 memory rounds;
4. transversal Z readout of both patches.

Both patches start in |0>, so every outcome is deterministic in the noiseless circuit. There
are three observables: `ZZ` (the lattice-surgery outcome, i.e. the product of the new seam Z
plaquettes in the first merged round), `Z_A` and `Z_B` (final readout). Noise is qLDPC 0.3.3's
`SI1000NoiseModel(p)` applied to the noiseless circuit. This is the paper's noise model and
toolchain (Stim 1.16.0, PyMatching 2.3.1, the artifact's `uv.lock`).

`test_lattice_surgery.py` checks three properties:

- every detector and observable is deterministic;
- the graphlike distance of each observable is 3;
- a logical X on patch A flips `ZZ` and `Z_A` but not `Z_B`.

## Decoding

The whole program is decoded as one window: 152 detectors, 598 graphlike edges, so there is
no residual-syndrome exchange between windows. The decoding graph is PyMatching's graphlike
reduction of the decomposed detector error model (DEM), with two changes:

- every boundary edge gets its own virtual vertex (302 vertices);
- weights are scaled to even integers 2·max(1, round(w/w_max·7)), the circuit-level weight
  range MicroBlossom's hardware graphs use.

With 200k shots per point, this quantization changes PyMatching's LER by less than the
statistical error.

The decoder is the deployed MicroBlossom service. The primal phase runs in the A72 Linux
decoder `microblossom-a72` (aarch64, executed under `qemu-aarch64`). It drives the
accelerator RTL that MicroBlossom generates for this graph, in its A72 configuration
(AXI4-Lite 32-bit map, clock/2, broadcast 0, convergecast 1, one context), simulated by
Verilator through the 32-bit MMIO bridge. The bridge exposes the vFPGA's 64 KiB folded
window. For each shot, the Rust reference tool checks two things:

- the decoded matching is a valid perfect matching of minimum weight (fusion-blossom serial);
- its correction reproduces the syndrome.

The correction edges are then mapped to observables.

Cross-checks on the same shots:

- `pymatching-dem`: PyMatching with the DEM's log-likelihood weights;
- `pymatching-integer`: PyMatching on the decoder's integer graph;
- `fusion-blossom-integer`: fusion-blossom's serial MWPM on the same graph.

## Latency

The A72 decoder's latency is modeled from measurements on rose (run r02: planar-d5
accelerator in the V80 A72 image, 204 cases decoded 500 times; p50 6.78 µs, p99 26.92 µs).
`latency.py calibrate` fits r02's per-case decode times to

    t = a·reads + b·writes + c + 4 ns · (accelerator cycles of the reads)

The fit uses the per-case MMIO counts, which the simulation reproduces exactly, and the
accelerator cycles of every read from the Verilator trace of the same cases. The simulated
accelerator is byte-identical to the board's RTL. The fit absorbs the primal's work between
accesses and the A72-to-PL access path into a, b and c.

`latency.py model` applies the fit to each lattice-surgery shot. It uses that shot's access
counts and accelerator cycles, all kept in `latency.csv`. Only the decode is timed (load,
solve, matching readout), as on the board.

QShell overhead (`report.py`) comes from the Fig. 7 MicroBlossom benches:

- **Fast path:** the PL cycles the QShell service adapter adds to one job's request and
  response records.
- **MMIO record path:** the extra 32-bit provider accesses that QShell framing costs when the
  CPU moves the records itself, as in the R5 packet-queue lane. These accesses are costed
  with the A72 fit.

The A72 slot does not carry QShell records yet, so both are reported.

QEMU user mode executes the A72 binary functionally. It does not model A72 timing, so time
comes only from the rose measurements.

## Running

    nix run .#lattice-surgery-sweep -- --out DIR --calibration a72-r02.json
    nix run .#lattice-surgery-report -- --sweep DIR --calibration a72-r02.json \
        --qshell-overhead FIG7_LOGS --out DIR/report

The calibration comes from:

    nix run .#microblossom-a72-sim-e2e -- --skip-contract --cases-file R02_CASES --repeat 1 \
        --cycle-trace --workdir DIR/d5-sim
    nix run .#lattice-surgery-latency -- calibrate --hardware-log R02_DECODE_CAPTURE \
        --sim-log DIR/d5-sim/decode.a72.log --sim-cycles DIR/d5-sim/decode.cycles --out a72-r02.json

## Confirming on hardware

A rose run would need an A72 boot image whose vFPGA carries the accelerator generated for this
graph. That means the A72 example's `microblossom-a72-coyote-application` built with this graph
in place of planar d5 (vertex_bits 10). It would also need `mb-run` with a cases file of these
syndromes and fusion-blossom's expected weights.
