# New results for the rebuttal

All measured on amy's V80 (2026-12-01), QShell V80 shell `zj8dpal9` with the
Helios d=9 circuit app `7xa3kp9g` in vFPGA 0, routed through an installed QShell
route. Raw data and tools: `.build/rebuttal-v80/` (`hw-runs/`, `tools/`,
`circuit-sim/`). Times use the 250 MHz shell clock (4 ns/cycle); Helios's own
decode counter runs on the same clock (verified below).

## Workload

SI1000 (qLDPC `SI1000NoiseModel`, Stim 1.16.0), rotated memory-Z, d=9,
**8 rounds** = 9 Z-detector layers, which is what the deployed circuit Helios
decodes. 4 noise rates × 50,000 shots, seeds 2026120200+i.
Note: the paper's Figs. 8–9 used a finite-memory Helios variant on 10 layers
(rounds = 9) in RTL simulation; that variant was never built for hardware.

## A: measured per-shot latency, one shot at a time (routed, k=1)

QShell hardware counters (snapshot after every shot) and Helios's decode counter:

| p | service round trip p50 / p99 / max | Helios decode p50 / p99 / max | host round trip p50 / p99 |
|---|---|---|---|
| 1e-3 | 1.83 / 2.00 / 2.24 µs | 172 / 312 / 572 ns | 5.3 / 6.5 µs |
| 3e-3 | 1.94 / 2.30 / 2.63 µs | 268 / 628 / 956 ns | 6.9 / 8.4 µs |
| 5e-3 | 2.05 / 2.49 / 2.86 µs | 376 / 812 / 1208 ns | 7.0 / 8.6 µs |
| 1e-2 | 2.23 / 2.69 / 3.04 µs | 556 / 1012 / 1404 ns | 5.6 / 7.0 µs |

- Service round trip = QShell ingress EOR accepted → matching correction EOR
  accepted (dispatch + queue + Helios + return validation).
- Per shot, service round trip = Helios decode + QShell return + **391 cycles
  exactly** (no variation over 50k shots). The constant is Helios's byte-serial
  native interface (47 B in, 228 B out) plus wrapper buffering and QShell
  dispatch/queue. So the latency tail is entirely the decoder's.
- QShell components (all p): dispatch 24 ns, queue 20 ns (constant);
  return 48–168 ns, a sawtooth 12 + 2·(round mod 16) cycles independent of the
  syndrome (TUM-DSE/QShell#6). Paper's RTL figure was 44 ns total
  (16 ingress + 28 return); hardware ingress is 44 ns and return averages 108 ns.
- Helios decode on hardware at p=5e-3 (376 / 812 / 1208 ns) is close to the
  paper's RTL numbers (380 / 852 / 1340 ns, finite-memory variant, 10 layers).

## Correctness: hardware vs RTL, bit for bit

Verilator simulation of the exact app RTL source (`1ffang0w…-helios-qshell-circuit-hw-src-d9`)
with a native request/response harness (`circuit-sim/helios_circuit_tb.sv`).
All 200,000 hardware shots (4 p x 50k): 0 mismatches in corrections and in
Helios's decode cycle count (tools/compare_rtl.py, circuit-sim/shards).

## B: k routes time-share one Helios (bounded scheduler, p=5e-3)

Each round, all k routes deliver a syndrome at once (k back-to-back transfers).

| k | mean service round trip / record | p99 | corrections differing from k=1 |
|---|---|---|---|
| 1 | 2.05 µs | 2.49 µs | — |
| 2 | 2.85 µs | 3.31 µs | 0 / 50,000 |
| 4 | 4.06 µs | 4.65 µs | 0 / 50,000 |

- QShell's queue stage stays 20 ns per route; waiting happens in the decoder
  (one record at a time).
- Model: serial service from the measured k=1 per-shot times, with 544 ns of
  each record overlapping the previous one (fitted on k=2), predicts k=4 at
  4.37 µs vs 4.06 µs measured (+7.7%, conservative).
- Decoder occupancy per record ≈ 1.54 µs on average, dominated by Helios's
  byte-serial I/O rather than decoding (the paper's capacity model uses decode
  time only).

## Wide Helios native interface (2026-12-02, same shell, same corpus)

Helios's native interface was byte-serial (47 B in, 228 B out, one byte per
cycle, plus a 32-cycle idle wait). It is now word-wide (Helios
`feat/wide-native-io` e171c9b; app `hb360pci…`, WNS +0.001 / WHS +0.010 ns).
Decoding stages are unchanged.

- Corrections: 200k/200k identical to the byte-serial run (itself bit-exact
  vs RTL); k=2/4 corrections identical to k=1.
- Helios decode distribution: unchanged (identical per shot).
- Service round trip = decode + return + **71 cycles** for every shot
  (was 391). Of the 71: QShell dispatch 6 + queue 5; the other 60 are the
  Helios-side adapter and native boundary.
- QShell's own share: dispatch 24 ns + queue 20 ns + return 48–168 ns
  (mean 108) = **~152 ns mean**. Return becomes a constant 48 ns with
  QShell#6 fixed (PR #8, shell rebuild running) → ~92 ns.

| p | service p50 / p99 / max (ns) | decode p50 / p99 / max (ns) | host p50 (µs) |
|---|---|---|---|
| 1e-3 | 548 / 724 / 956 | 172 / 312 / 572 | 5.6 |
| 3e-3 | 664 / 1024 / 1352 | 268 / 628 / 956 | 5.7 |
| 5e-3 | 772 / 1208 / 1580 | 376 / 812 / 1208 | 4.2–5.7 |
| 1e-2 | 952 / 1412 / 1764 | 556 / 1012 / 1404 | 6.1 |

Byte-serial at 5e-3 was 2052 / 2488 / 2860 ns.

Sharing (p=5e-3, mean service per record): k=1 799 ns, k=2 850 ns,
k=4 1185 ns (byte-serial: 2079 / 2850 / 4060).

Files: `.build/rebuttal-v80/hw-runs/wide-{a,b}-*.jsonl` and `.summary.json`.

## Constant QShell overhead (QShell#6 fixed, 2026-12-02 02:44 UTC)

Shell rebuilt from QShell `fix/direct-ownership-lookup` d4ee55e (PR #8; shell
`3vr975id…` WNS 0.000 / WHS +0.013 ns) with the wide app `pdw2jz3b…`
(WNS 0.000 / WHS +0.009 ns). Files `hw-runs/b-wide-*`.

- **QShell overhead is constant for every shot: dispatch 24 + queue 20 +
  return 48 = 92 ns** (all 200k shots, all p, k=1).
- Service = decode + return + 71 cycles, every shot. Corrections identical
  to byte-serial for all 200k shots; k=2/4 identical to k=1.

| p | service p50 / p99 / max (ns) | decode p50 / p99 / max (ns) |
|---|---|---|
| 1e-3 | 504 / 644 / 904 | 172 / 312 / 572 |
| 3e-3 | 600 / 960 / 1288 | 268 / 628 / 956 |
| 5e-3 | 708 / 1144 / 1540 | 376 / 812 / 1208 |
| 1e-2 | 888 / 1344 / 1736 | 556 / 1012 / 1404 |

Sharing at p=5e-3 (mean service per record): k=1 739, k=2 886, k=4 1168 ns.
With sharing, return rises only when another route's correction is ahead
(k=2: 48–76 ns, mean 50; k=4: 48–124 ns, mean 56).

Breakdown at p=5e-3 median: decode 376 + Helios adapter 240 + QShell 92 = 708 ns.

## QShell with a trivial decoder: loopback (2026-12-02 ~09:11 UTC)

Shell 3vr975id (PR #8) with its own one-register loopback partial
(`amy-deploy/images/loopback-direct-lookup-vfpga_c0_0.pdi`), 20,000 records each,
`hw-runs/loopback-{47,228}.jsonl`. Every record identical:

| record each way | service round trip | dispatch | queue | return |
|---|---|---|---|---|
| 47 B payload (2 beats) | 35 cycles = 140 ns | 24 ns | 20 ns | 48 ns |
| 228 B payload (5 beats) | 47 cycles = 188 ns | 24 ns | 20 ns | 48 ns |

So QShell's full cost (shell + vFPGA boundary + record transfer, app = 1 register)
is 140 ns for minimal records. The three named counters (92 ns) miss the record
movement through the shell and boundary. +3 beats each way cost +12 cycles:
the shell stores whole records before forwarding (validate-then-forward).
Helios-sized records (2 in / 5 out) → ~150-160 ns QShell.

## Shortened QShell fast path on the V80: Helios (2026-12-03 ~16:25-16:41 UTC)

Build D: shell `dd7qixjl` + streaming Helios app `pm01xcbg` (WNS +0.043 / WHS +0.010 ns).
`hw-runs/d-*` (first session) and `hw-runs/{c2,d2}-*` (same-session A/B: previous shell + build C
app, then build D). All corrections identical to build C (350k in d-, A and B k=4 in c2-/d2-).

End-to-end (service round trip) p50/p99, exclusive single stream, every percentile exactly 60 ns
faster than build C (d- and d2- identical at p=5e-3):

| p | build C | build D | Helios in its slot (D minus 64 ns) |
|---|---|---|---|
| 1e-3 | 464 / 604 | 404 / 544 | 340 / 480 |
| 3e-3 | 560 / 920 | 500 / 860 | 436 / 796 |
| 5e-3 | 668 / 1104 | 608 / 1044 | 544 / 980 |
| 1e-2 | 848 / 1304 | 788 / 1244 | 724 / 1180 |

Sharing (bounded scheduler, p=5e-3), mean per record, ns:

| run | k=1 | k=2 | k=4 | host group p50 at k=4 |
|---|---|---|---|---|
| c- (build C, 12-02) | 699 | 735 | 801 | 7910 |
| d- (build D, 16:25) | 659 | 769 | 1022 | 6200 |
| c2- (build C, 16:37) | 699 | 743 | 826 | 7760 |
| d2- (build D, 16:40) | 659 | 704 | 774 | 7810 |

Same-session, build D is 40-52 ns faster than build C at every k. The d- k=4 outlier coincides
with ~1.6 us faster host group round trips: the k transfers arrive closer together and Helios
holds only about two requests, so later shots wait for earlier decodes inside the measured span
(confirmed in RTL simulation with the real Helios wrapper, `.build/repipeline/share_helios_tb.sv`).
The sharing numbers therefore depend on host arrival spacing; QShell's own scheduling cost under
sharing is the record queue, 5 cycles = 20 ns (k=1 bounded 628 vs exclusive 608 ns p50).

## Shortened QShell fast path on the V80: loopback (2026-12-03 ~16:02 UTC)

Shell `dd7qixjl` (QShell `perf/fast-path-latency` 0b5c69f; WNS +0.043 / WHS +0.010 ns)
with its own loopback partial, 20,000 records each, `hw-runs/d-loopback-{47,228}.jsonl`.
Every record identical:

| record each way | service round trip | dispatch | queue | return |
|---|---|---|---|---|
| 47 B payload (2 beats) | 26 cycles = 104 ns (was 140) | 16 ns | 0 ns | 36 ns |
| 228 B payload (5 beats) | 29 cycles = 116 ns (was 188) | 16 ns | 0 ns | 12 ns |

Matches the RTL-trace prediction exactly. Exclusive services skip the record queue,
the dispatcher drops two idle states, and the correction router validates the header
while the payload arrives, so QShell's cost barely depends on record size now.

## Streaming Helios adapter on the V80 (shell 3vr975id, app skmg5jpm, WNS 0.000 / WHS +0.010 ns)

Runs in `.build/rebuttal-v80/hw-runs/c-*` (`build-c-runs.sh`). Every record is exactly 40 ns (10 cycles) faster than the buffered adapter; QShell counters unchanged (dispatch 24, queue 20, return 48 ns). Corrections identical to the buffered runs for all files, including k=2 and k=4.

| p | service p50 / p99 / max (ns) | decode p50 (ns) |
|---|---|---|
| 1e-3 | 464 / 604 / 864 | 172 |
| 3e-3 | 560 / 920 / 1248 | 268 |
| 5e-3 | 668 / 1104 / 1500 | 376 |
| 1e-2 | 848 / 1304 / 1696 | 556 |

Sharing at p=5e-3, mean per record: k=1 699 ns, k=2 735 ns, k=4 801 ns (buffered: 739 / 886 / 1168). Host p50 5.3–7.9 µs.
