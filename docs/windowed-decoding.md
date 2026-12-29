# Windowed decoding and residual syndromes

Sliding-window decoders (Skoric et al., Nat. Commun. 2023) decode a stream in
overlapping windows. A window over layers `[t, t + n_com + n_buf)` commits
only the matched edges that touch its commit region `[t, t + n_com)`. A
committed edge that crosses the commit boundary leaves a *residual syndrome*
on its endpoint in the buffer region, which is the start of the next window.
The next window must see that detector flipped, or it re-explains a defect
that is already explained.

QShell forwards these residual syndromes between the windows of a stream:

1. The decoder service computes them and returns them with its commit, as
   residual entries of the window's final `pauli_frame_xor` correction
   (see [record ABI](contracts/control-mmio.md)). Each entry is a 64-bit XOR
   mask for payload word `word_index` (payload bytes `8w`–`8w+7`) of the
   stream's next window request, in the decoder's own request layout. The
   shell does not interpret the request format.
2. The shell keeps the words per frame context, alongside the Pauli frame,
   and XORs them into the first record (sequence 0) of the next window when
   it reaches the decoder slot.
3. A window whose predecessor has not committed is held at its decoder slot
   input, behind the scheduler's per-slot output queue. Clearing or
   releasing the frame context discards pending residuals and releases a
   held window.

Forwarding is a per-stream choice made when the frame context is bound
(`initialize_frame_context` flag bit 0) and a compile-time feature of the
shell (`RESIDUAL_FORWARDING` on `qshell_dynamic_service`). A window is one
QShell round, closed by `END_OF_ROUND`. Window and commit-region sizes are
properties of the decoder service; the shell needs only the round boundary.

## Limits

- At most four residual words per commit (one 256-detector boundary layer).
  Words beyond the next window's first record are not applied.
- A held window blocks its own decoder slot until the commit arrives; other
  slots are unaffected.
- Parallel-window decoding, where windows exchange residuals in both
  directions, is not covered.

## Cost

With forwarding built, the first beat of each window's first syndrome record
spends one extra cycle at the slot input (registered store lookup), and
every `pauli_frame_xor` commit spends one extra cycle in the frame commit
(the payload checks are registered, then the commit is decided). From the
frame commit of window `k`, window `k+1` reaches the decoder slot after 7
cycles.

On the V80 (out-of-context synthesis, frame commit plus two slot stages,
`qshell-v80-residual-forwarding{,-baseline}-synthesis-analysis`), forwarding
adds about 4.9k LUTs and 2.9k flip-flops (11,349 against 6,484 LUTs, 9,800
against 6,862 FFs): 1.7k LUTs and 1.5k FFs for the four-context residual
store, about 1.2k LUTs and 0.35k FFs per decoder slot for the 512-bit XOR
stage, and the rest for residual parsing in the frame commit. Both builds
meet 333 MHz in this out-of-context synthesis (WNS +0.028 ns with
forwarding, +0.199 ns without); the worst path with forwarding is the
existing frame-store entry check, not a residual path.

## Experiment

`nix run .#qshell-windowed-decoding -- --distance 5 --rounds 20 --p 0.003 --shots 10000`
decodes a Stim rotated surface-code memory-Z circuit with qLDPC's SI1000
noise model three ways through the resident RTL in Verilator: one window per
shot, sliding windows with residual forwarding, and sliding windows without
it. PyMatching runs behind the decoder-slot interface and the prediction is
read back from the shell's Pauli frame; every shot is also checked against a
software model of the shell. `nix flake check` runs a short version
(`checks.qshell-windowed-decoding`) and the directed testbench.

### Helios as the decoder

`--decoder helios` runs the Helios RTL instead of PyMatching: the
`helios_qshell_window_adapter` of helios-coyote (branch with the
`WINDOW_ENDS` core option, see its `docs/window-ends.md`), built for d=5 as
two Verilator peers, `helios-window-peer-window` (10-layer windows, 5
committed) and `helios-window-peer-whole` (one 20-layer window):

```
nix run .#qshell-windowed-decoding -- --decoder helios --distance 5 --rounds 19 \
  --helios-window-peer <helios-coyote>#helios-window-peer-window/bin/... \
  --helios-whole-peer <helios-coyote>#helios-window-peer-whole/bin/... \
  --simulator <this flake>#qshell-windowed-decoding-sim/bin/qshell-windowed-decoding-sim
```

The adapter decodes each window with a closed past face and, except for the
last window, an open future face, and returns the committed observable flip
and residual words itself. Its request payload is `u32 frame_generation |
u16 window | u16 flags` followed by the window's Z-detector bitmap in Helios
grid order; the testbench route then takes the Helios window schema and the
adapter's correction endpoint (`+SYNDROME_SCHEMA`, `+CORRECTION_ENDPOINT`).
The tool checks every window twice: the native Helios corrections must
explain the syndrome the decoder was given, and the observable flip and
residual words recomputed from them must equal the adapter's correction.
Rounds must make the detector layers tile into 10-layer windows that
advance by 5 (19 rounds give 20 layers and three windows).

### On the V80

`qshell-v80-residual-forwarding-shell` is the single-region V80 shell with
`RESIDUAL_FORWARDING` (CMake option `QSHELL_RESIDUAL_FORWARDING`).
helios-coyote builds the d=5 window and whole-shot applications against it
(`helios-d5-{window,whole}-qshell-v80-residual-forwarding-app`), and the
Verilator peers `helios-window-peer-v80-{window,whole}` from the same sources.

A hardware run is checked against two Verilator references of the same RTL
on the same syndromes:

```
nix run .#qshell-windowed-decoding -- --decoder helios --distance 5 --rounds 19 \
  --p 0.001 --seed 22 --shots 50000 --simulated-shots 2000 \
  --helios-window-peer .../helios-window-peer-v80-window \
  --helios-whole-peer .../helios-window-peer-v80-whole \
  --simulator <this flake>#qshell-windowed-decoding-sim-single-region/bin/qshell-windowed-decoding-sim \
  --export ref/
qshell windowed-replay --payloads ref/forward/payloads.txt \
  --drain-payload $(cat ref/forward/drain.txt) --forwarding --output forward.jsonl
python3 tools/windowed-decoding/compare_hardware.py --export ref/ --mode forward=forward.jsonl
```

`--export` writes per mode the window payloads, the records of the software
shell model with the Helios RTL (every shot) and the applied records and
frame word of the single-region QShell RTL (the simulated shots).
`windowed-replay` uses the testbench's route, endpoint and context
identifiers, so every hardware record must equal both references byte for
byte. Corrections differ in length, and Coyote passes an application's host
output on only against host writes of the same length, so the command keeps
one-beat writes outstanding and ends with empty-commit windows that complete
them.
