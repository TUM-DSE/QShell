# Fig. 7 latency benches

`evaluate-latency` runs eight Verilator lanes, one per Fig. 7 bar. Each lane simulates the
native decoder interface and the QShell (QSH2) service of the same decoder on the same
workload and counts 4 ns cycles. `nix/latency.nix` builds them.

| Lane | Bench | RTL source |
|---|---|---|
| Helios U280/V80 d=3, V80 d=9 | `helios/helios_latency_tb.sv`, `helios/types.sv` | hardware source of the V80 d=3/d=9 images, helios-coyote `be01905` |
| MicroBlossom U280/V80 d=3, V80 d=9 (host-driven) | `microblossom/micro_top.sv`, `micro_bridge.cpp`, `micro_host.rs` | hardware source of the V80 d=3 image (micro-blossom `0578999`) and d=9 image (`aba2ba6`) |
| MicroBlossom V80-R5 d=3, d=9 | `r5/r5_top.sv`, `r5/r5_bench.cpp` | R5 co-processor application source, micro-blossom `b736bd2`, provider RTL from its Coyote input |

The benches are the ones of the submitted measurements, unchanged. The paper ran the Helios
bench in Vivado XSim (2023.2 for U280, 2025.1 for V80); Verilator 5.040 gives the same cycle
counts. The MicroBlossom benches ran in Verilator already.

The U280 images were built against QShell `750a44f` with a frame-store timing patch. Their
simulated RTL differs from the V80 d=3 RTL only in the QShell ABI header
`abi-u280/qshell_abi_generated.svh` (that revision's generated header: it adds the peer-datapath
snapshot constants and lacks the route-fence and MicroBlossom schema constants). `nix/latency.nix` swaps it in.

Before building a model, `nix/latency.nix` hashes every source tree and stops unless it equals
the digest recorded with the submitted data (`hardware_tree_sha256` in
`reference/figure7_latency.json`). The image ships the models, not the sources:
`latency-lanes.json` records each lane's source store path and digest, and `evaluate-latency`
compares them with the submitted data again. For the R5 lanes the RTL source is the same store
path as recorded (`hardware_source_store_path` in `reference/figure7_r5_latency.json`).

What each lane measures:

- Helios: native and wrapped decoders side by side, first request handshake to last correction
  handshake. Zero syndrome, one nonzero syndrome (plotted) and, for d=3, two more directed
  syndromes. The testbench checks the response bytes against reference corrections and kernel
  counters.
- MicroBlossom host-driven: the Rust primal drives the native MBQ1 core and the QSH2
  application through a binary bridge; first BeginJob handshake to final EndJob response over
  the complete command sequence. CPU and PCIe time are excluded (the simulation clocks stop
  while the primal computes). The correction must reproduce the syndrome with optimal weight.
- MicroBlossom V80-R5: the production C service and Rust primal, compiled for the host, drive
  the provider and accelerator RTL through MMIO; first request beat to last response beat.
  No ARM instructions execute, so CPU instruction time and the PS-PL path are excluded.
