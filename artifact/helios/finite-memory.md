# Finite-memory SI1000 decoding with Helios RTL

The `helios-finite-memory-sim` package runs the actual Helios native Verilog
union-find core in Verilator, with explicitly adapted d3 and d9 decoding graphs.
It is not a software union-find surrogate and does not execute an FPGA image.

## Graph and protocol

Stim `surface_code:rotated_memory_z`, distance=rounds=3 has 16 Z-check detectors
across four time layers. The adapter maps them bijectively to a 4x1x4 native grid;
it does not XOR-fold the last layer into the first. Opposite CSS checks are not
used by the memory-Z decoder, but every sampled shot is retained.

`HELIOS_FINITE_MEMORY` closes the initial temporal boundary and adds the two
longitudinal circuit-hook connections per temporal interval. All 55 projected
SI1000 detector/observable signatures are then represented. Edge weights remain
uniform at two, rather than likelihood-calibrated. Helios's processing units,
union-find/root logic and scheduling controller are otherwise retained.
A readout register relays the temporal correction stream past the now-disabled
initial boundary. The added hooks use the existing hook neighbor ports.

The finite configuration supports these native formats:

| Spatial distance | Detector layers | Z detectors | Request bytes | Response bytes | Correction bits/frame |
|---|---:|---:|---:|---:|---:|
| 3 | 4 | 16 | 6 | 15 | 17 |
| 9 | 10 | 400 | 52 | 263 | 208 |

The hook field retains its minimum native reservation and expands to cover every
finite-window hook. d3 has two hooks and one reserved zero slot per frame; d9 has
32 hooks. The serializer emits MSB-first and right-pads a partial final byte.
All 1,945 projected d9 SI1000 signatures are covered without folding detector time.
Normal FPGA packages do not enable this compile definition; their old graphs and
interfaces remain unchanged. Existing FPGA area and latency numbers must not be
silently attributed to this finite-memory variant.

## Validation and sampling

```sh
nix build .#checks.x86_64-linux.finite-memory-rtl
nix build .#checks.x86_64-linux.finite-memory-d9-rtl
nix run .#helios-finite-memory-sim -- +input=REQUESTS.txt +output=RESPONSES.txt
nix run .#helios-finite-memory-d9-sim -- +input=REQUESTS.txt +output=RESPONSES.txt
```

`hw/tests/finite_memory_vectors.py` generates zero plus every elementary graph
error, audits a supplied SI1000 corpus against the native graph, and encodes every
shot. The RTL receives only native syndrome bytes, never actual sampled logical
observables. Validation checks response lengths/padding, reconstructs every
correction's syndrome and observable parity, and checks elementary cases before
writing shot predictions for the external QShell scorer. A mismatch or timeout
fails the run; no shots are dropped. The scorer alone reads Stim observable truth.

Use `prepare --distance 3` or `prepare --distance 9` to select the native format.
Complete d3 and d9 SI1000 sweeps (10,000 shots each at p=.0003,.001,.003,.01)
passed these checks. The d9 zero/1,945-elementary gate and a 1,000-shot SI1000
pilot also passed. The d9 sweep used fixed 1,000-shot batches in separate simulator
processes, with the common elementary gate checked once and every sampled
correction still validated. Batch outputs were merged in original shot order;
reset cadence and offsets are retained in the results.
These are exploratory RTL-backed LER datasets with confidence intervals, not
hardware timing, R5, QShell-transport or per-round deadline measurements.

## Optional complete native service timing

Add `+timing=TIMING.csv` to either simulator. Response bytes/format and stimulus
cadence are unchanged. CSV records local shot index and absolute timestamps in
2 ns half-cycle ticks: first request presentation (falling edge), first/last
request acceptance (rising edges), first/last response handshakes (rising edges),
and the next permitted request presentation (falling edge). Clock period is 4 ns.
Complete response latency is `(last_response_tick-presentation_tick)/2` cycles;
complete conservative occupancy is `(reuse_tick-presentation_tick)/2` cycles.
Neither quantity is the decoder's internal counter.

The sender deliberately retains the original testbench's one idle clock between
bytes, while honoring input backpressure; the receiver is always ready. A real
continuously-valid sender may transfer faster. These measurements characterize
this explicit native boundary, not maximum ingress throughput or total host /
Coyote / QShell latency, and do not establish FPGA timing closure at 250 MHz.
After the final response the bench waits for a falling edge, then eight full idle
cycles; the next send presents on the following falling edge. Thus rearm adds
9.5 cycles after the final response handshake. It checks the complete request
count, input readiness and absence of extra output at rearm. Every shot retains
independent finite temporal boundaries while the decoder instance is reused;
reset is only at simulator-process start. Reordering/repetition compared against
reset-isolated cases must validate both response identity and occupancy before
using a bulk timing sweep. The rearm interval is a conservative measured policy,
not a claim that eight cycles are the minimum possible safe interval.
