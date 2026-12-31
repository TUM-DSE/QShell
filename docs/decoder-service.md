# Decoder service (qshelld)

`qshelld` owns one board: it loads decoders into the slots of a QShell shell
when clients ask for them and installs the clients' routes. Syndromes and
corrections do not pass through it; clients exchange them with the FPGA
through Coyote as before.

## Running

```sh
sudo qshelld --catalog "$(nix build --print-out-paths .#<catalog>)/index.json" \
  --state /var/lib/qshell/v80.json --socket /run/qshell/qshelld.sock
```

`qshelld` runs in the foreground until SIGINT or SIGTERM, logs to stderr and
prints one JSON line on stdout when it accepts connections. It never forks, so
a systemd unit with `Type=simple` runs it unchanged. It needs root (QShell
control and partial reconfiguration require `CAP_SYS_ADMIN`).

- **Board claim.** At start it runs `claim --board <board>` (coyote-nix,
  `--claim-command` to name the program, `--no-claim` to skip). If the caller
  already holds the board, nothing new is claimed and nothing is released;
  otherwise the claim is released on exit.
- **Shell identity.** The shell reports a 256-bit identity in its control
  registers (`QSHELL_SHELL_IDENTITY`, set from Nix by
  `lib.mkIdentifiedShellPackage`). `qshelld` refuses a board whose shell has no
  identity, a catalog for another identity and a state file for another
  identity (`--reset-state` discards such a state file).
- **State.** The state file records which decoder each slot holds and the
  installed routes. On start the routes of the previous run are removed, and a
  slot's recorded decoder is trusted only while its QShell service binding still
  has the recorded generation (a reprogrammed board loses it). A clean stop
  releases every route and keeps the slots' decoders.
- **Socket.** Mode 0600, owned by `--socket-user` (default `SUDO_USER` under
  sudo); only that user and root may connect. Clients of the board share
  `<socket>.data-lock` to serialize their data-path batches.

`qshelld --catalog index.json --check-catalog` prints the catalog's decoders
and exits without touching a board.

## Slots and admission

Every slot runs a QShell service bound at start (endpoint r+1 in slot r) with
the same scheduler: bounded mode, the shell's route capacity as stream limit,
the catalog's largest record. QShell rejects scheduler changes while any route
exists, so slots are configured once.

A request names a code family and distance (and optionally a decoder class
and a deadline). The admission planner chooses, in this order, a loaded decoder
without routes, a loaded decoder whose contract allows sharing (bounded queue,
stream limit), or a free slot that has an image of a matching decoder. A
decoder without routes keeps its slot until another request needs the slot;
a decoder with routes is never displaced. A request that does not fit is
refused with the planner's reason. Reconfiguration checks the image's sha256
and the shell identity first and skips a slot that already holds the image.

## Clients

```cpp
#include <qshell/service_client.hpp>

qshell::service::decoder_options options;
options.family = "surface_code";
options.distance = 9;
auto decoder = qshell::service::open_decoder(options);
auto correction = decoder.decode(syndrome_payload);
// The route is released when `decoder` is destroyed or its process exits.
```

The handle's `endpoint()` names the route (capability, context, round, route
version, endpoints, schemas, correction size, gateway vFPGA, return mode) for
clients that drive Coyote themselves.

From the shell:

```sh
qshell request --family surface_code --distance 9 --payloads d9.hex --output out.jsonl --hold
qshell list
qshell release --capability 3
```

`qshell request` prints the handle as one JSON line, decodes the payloads (one
record per round), and with `--hold` keeps the route until SIGINT/SIGTERM. Its
exit status is 4 when the request is refused. The output has the format of
`qshell replay`, so `qshell check-results` compares it with expected results.

## Catalog

`lib.mkDecoderCatalog { name; shell; regions; decoders; }` writes `index.json`
for one shell: the shell's identity and slot classes, and per decoder its
contract (`lib.decoderContract`) and one partial image per slot it was built
for. An image is indexed only when its application package records the
shell's identity (from the shell metadata) and passes the 333 MHz timing
verdict; others are listed under `excluded`. Correction records have a fixed
size per decoder, the contract's correction `max_payload_bytes`.

## Hardware test

A `service` step of `lib.mkHardwareTest` runs a scenario: start or restart
qshelld, clients that request decoders (and decode a corpus through them),
crash or release them, stop qshelld. `qshell check-results` judges each action
(admitted or refused, reconfigured or not, shared, same slot, released) and
compares every decoded corpus with its expected results byte for byte.

## Limits

- One board per qshelld; one user per socket; no eviction.
- Coyote's gateway vFPGA has one host stream and QShell returns every
  correction on it, so the data path does not separate clients: batches of
  different processes must not overlap (the data-path lock serializes them).
- Coyote cannot unload a slot; a free slot keeps its last image.
