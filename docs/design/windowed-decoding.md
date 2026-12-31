# Windowed decoding and residual syndromes

A sliding-window decoder (Skoric et al., Nat. Commun. 2023) decodes a long stream in overlapping windows. A window over layers `[t, t + n_com + n_buf)` keeps only the matched edges that touch its commit region `[t, t + n_com)`. A kept edge that crosses the commit boundary leaves a *residual syndrome* at its far end, inside the next window. The next window must see that detector flipped, or it explains the same defect again.

QShell passes residual syndromes from one window to the next:

1. The decoder returns them with its commit, as residual entries of the window's last `pauli_frame_xor` correction (see [frame contexts](../reference/control-mmio.md#frame-contexts)). Each entry is a 64-bit XOR mask for payload word `word_index` (bytes `8w` to `8w+7`) of the next window's request. QShell does not read the request layout.
2. QShell stores the words per frame context and XORs them into the first record of the next window when it reaches the decoder slot.
3. A window that arrives before its predecessor has committed waits at the slot input. Clearing or releasing the frame context drops the words and releases the window.

A window is one QShell round, closed by EOR. Window sizes belong to the decoder.

Forwarding is chosen per stream (bit 0 of the `initialize_frame_context` flags). The shell must be built with it, for example `qshell-v80-residual-forwarding-shell`.

## Limits and cost

- At most four residual words per commit, one 256-detector boundary layer.
- A waiting window blocks its own slot. Other slots go on.
- Parallel-window decoding, with residuals passed both ways, is not supported.
- The first beat of each window takes one extra cycle at the slot input, and each frame commit one extra cycle.
- On the V80, out of context, forwarding adds about 4.9k LUTs and 2.9k flip-flops and still meets 333 MHz.

## Experiment

`qshell-windowed-decoding` decodes a rotated surface-code memory-Z circuit with SI1000 noise three ways through the QShell RTL in Verilator: one window per shot, sliding windows with forwarding, and sliding windows without. The prediction is read from the shell's Pauli frame and checked against a software model of the shell.

```sh
nix run .#qshell-windowed-decoding -- --distance 5 --rounds 20 --p 0.003 --shots 10000
```

The decoder is PyMatching by default. `--decoder helios` or `--decoder microblossom` runs that decoder's RTL as an external Verilator peer. `--export DIR` writes the window payloads and expected records. `qshell windowed-replay` sends them through a board, and `tools/windowed-decoding/compare_hardware.py` compares the results byte for byte. `nix flake check` runs a short version.
