# One self-checking XSim run of the loopback application behind the resident
# QShell service (see sim-loopback.nix). Environment: name, board, XDB (the
# board's xdb wrapper), SIM_PACKAGE, SYNDROME/CORRECTION/ZEROS (record hex),
# SIM_XILINX_VERSION and DEFAULT_* Xilinx locations.
usage() {
  echo "usage: $name [--out DIR]" >&2
  echo "Runs the $board loopback app in XSim behind the resident QShell service and checks it." >&2
}

out=""
keep=0
while [ "$#" -gt 0 ]; do
  case "$1" in
  --out)
    out="$2"
    keep=1
    shift 2
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    usage
    exit 2
    ;;
  esac
done
if [ -z "$out" ]; then
  out="$(mktemp -d "${TMPDIR:-/tmp}/$name.XXXXXX")"
fi
mkdir -p "$out"
out="$(cd "$out" && pwd)"

export COYOTE_NIX_XILINX_SHELL="${COYOTE_NIX_XILINX_SHELL:-$DEFAULT_XILINX_SHELL}"
export COYOTE_NIX_XILINX_SHARE_ROOT="${COYOTE_NIX_XILINX_SHARE_ROOT:-$DEFAULT_XILINX_SHARE_ROOT}"
export COYOTE_NIX_XILINX_VERSION="$SIM_XILINX_VERSION"
export COYOTE_NIX_NCURSES6_LIB="${COYOTE_NIX_NCURSES6_LIB:-$DEFAULT_NCURSES6_LIB}"
export XDB_ROOT="$out/xdb"
export XDB_SIM_WORKSPACE="$out/workspace"
export XDB_SIM_SESSION="$name-$$"

step_name=""
close_session() {
  "$XDB" sim close --force >/dev/null 2>&1 || true
}
fail() {
  echo "FAIL: $board loopback simulation: $1" >&2
  if [ -n "$step_name" ] && [ -s "$out/$step_name.err" ]; then
    tail -n 20 "$out/$step_name.err" >&2
  fi
  "$XDB" sim bundle --out "$out/bundle" >/dev/null 2>&1 || true
  close_session
  for log in "$XDB_ROOT"/sessions/*/vivado.log; do
    if [ -f "$log" ]; then tail -n 40 "$log" >&2; fi
  done
  find "$XDB_SIM_WORKSPACE" -name '*.log' -exec grep -H '^ERROR' '{}' + 2>/dev/null | head -n 20 >&2 || true
  echo "Outputs: $out" >&2
  exit 1
}

# step NAME COMMAND...: run an xdb command, keep its JSON as NAME.json.
step() {
  step_name="$1"
  shift
  if ! "$@" >"$out/$step_name.json" 2>"$out/$step_name.err"; then
    fail "$step_name failed"
  fi
}
# expect NAME DESCRIPTION JQ-FILTER: check NAME.json.
expect() {
  if ! jq -e "$3" "$out/$1.json" >/dev/null; then
    fail "$2 (see $out/$1.json)"
  fi
}

echo "$name: launching XSim (outputs in $out)"
trap close_session EXIT
step launch "$XDB" sim launch "$SIM_PACKAGE"

# The testbench holds reset for 80 ns.
step reset-run "$XDB" sim run 100 ns
step reset "$XDB" sim assert-signal /tb_user/aresetn 1

step magic "$XDB" sim service-csr read 0x000 --timeout 10
expect magic 'service magic is not "QSC1"' '.value_hex == "0x31435351"'
step csr-write "$XDB" sim service-csr write 0x100 0x123456789abcdef0
step csr-readback "$XDB" sim service-csr read 0x100 --timeout 10
expect csr-readback "service CSR 0x100 did not read back" \
  '.value_hex == "0x123456789abcdef0"'

step write-input "$XDB" sim mem write host 0x1000 --hex "$SYNDROME"
step clear-output "$XDB" sim mem write host 0x2000 --hex "$ZEROS"
step transfer "$XDB" sim with-trace --transactions --for 2 us -- \
  xdb sim invoke local-transfer --src-addr 0x1000 --dst-addr 0x2000 --len 64
step completed "$XDB" sim completed local-transfer --count 1 --timeout 10
step output "$XDB" sim mem read host 0x2000 64
expect output "returned record is not the loopback correction" \
  ".data_hex == \"$CORRECTION\""

step status "$XDB" sim coyote-status
expect status "Coyote simulation reported a protocol error" \
  '.last_protocol_error == ""'

step_name=""
step close "$XDB" sim close
trap - EXIT

# xdb does not report a testbench or RTL $fatal/$error; XSim logs it.
if grep -E -h '^(Fatal|Error):' "$XDB_ROOT"/sessions/*/vivado.log >"$out/simulation-errors.txt"; then
  fail "the simulation reported errors: $(head -n 1 "$out/simulation-errors.txt")"
fi

echo "PASS: $board loopback simulation (magic QSC1, CSR readback, record returned as correction, 1 completion)"
find "$out" -maxdepth 1 -name '*.err' -empty -delete
if [ "$keep" = 0 ]; then
  rm -rf "$out"
else
  echo "Outputs: $out"
fi
