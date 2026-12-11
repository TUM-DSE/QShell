# Heterogeneous replay

`qshell mixed-replay` issues one record per manifest stream per round. Each
stream targets one service endpoint and physical RP, and may use a different
schema, input payload file, known-answer file, and correction response bound.
The TSV manifest has exactly eleven tab-separated fields, in this order:

```text
endpoint  region  source_endpoint  correction_endpoint  capability  context  syndrome_schema  correction_schema  payload_hex_file  expected_correction_hex_file  response_bound_bytes
```

Fields are unsigned decimal numbers except the two file paths. Data files have
one hex-encoded payload per nonblank line; `#` lines are ignored. Input and
known-answer files must have the same number of records for every stream. The
known-answer file contains the expected correction payload for each input
round. Paths are resolved relative to the manifest file. `response_bound_bytes`
includes the 48-byte QShell record header.

Example invocation:

```sh
qshell mixed-replay --manifest streams.tsv --output replay.jsonl --setup
```

`--setup` resets the epoch and allocates service bindings in ascending region
order (the current QShell datapath has four physical RP slots). The manifest
must include a real service stream for every region from
zero through the highest region; setup fails if the allocated physical slot
does not match. Without `--setup`, sparse regions are allowed, but each active
service binding and route owner/generation must match the manifest before and
during replay. The Coyote gateway vFPGA remains 0; `--device` selects the FPGA
device and does not mean physical RP.

The host API exposes completed transfer counts, not actual received byte
counts. Therefore each destination descriptor uses that round's exact
known-answer record length (header plus expected payload), not a shared maximum
window. Coyote's read credit logic counts requested beats and does not
terminate from TLAST; a whole-beat short response times out. Each receive buffer
is prefilled with bytewise complements of the expected record, then payloads
are compared against the known answer. Header-declared length alone is not
evidence that DMA wrote that many bytes. This interface requires deterministic
known answers to size and validate responses; the transport API cannot report
exact received-byte counts independently of those answers.
