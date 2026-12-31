# One self-checking XSim run of the loopback application behind the resident
# QShell service: service magic, a service CSR write and readback, one record
# through the service and the loopback, and its completion. `app` is the
# command (`sim-loopback-<board>`); `check` runs it in the build sandbox.
{
  pkgs,
  board,
  simPackage,
  xdbWrapper,
  vivado,
  xilinxShell,
  xilinxShareRoot,
  simXilinxVersion,
  revisions,
}:
let
  name = "sim-loopback-${board}";
  xdb = "${xdbWrapper}/bin/${xdbWrapper.meta.mainProgram}";

  # A one-beat QSH2 syndrome record: 48-byte header and 16 payload bytes
  # (record ABI, docs/contracts/record-abi.md). Class syndrome, END_OF_ROUND,
  # context 0x1234, round 1, schema 1, source 0x80000001, destination 0,
  # capability 1, route version 0, sequence 0.
  syndrome =
    "5153483202010100300000001000000034120000010000000100000001000080"
    + "000000000100000000000000000000000011223344556677"
    + "8899aabbccddeeff";
  # The loopback returns it as a correction: class 2, schema 1, source and
  # destination swapped, sequence 0; payload and the other fields unchanged.
  correction =
    "5153483202020100300000001000000034120000010000000100000000000000"
    + "010000800100000000000000000000000011223344556677"
    + "8899aabbccddeeff";
  zeros = builtins.concatStringsSep "" (builtins.genList (_: "00") 64);

  app = pkgs.writeShellApplication {
    inherit name;
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
      vivado
      xilinxShell
    ];
    meta = {
      description = "Run the QShell ${board} loopback simulation and check its result";
      mainProgram = name;
    };
    text = ''
      usage() {
        echo "usage: ${name} [--out DIR]" >&2
        echo "Runs the ${board} loopback app in XSim behind the resident QShell service and checks it." >&2
      }

      out=""
      keep=0
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --out) out="$2"; keep=1; shift 2 ;;
          -h | --help) usage; exit 0 ;;
          *) usage; exit 2 ;;
        esac
      done
      if [ -z "$out" ]; then
        out="$(mktemp -d "''${TMPDIR:-/tmp}/${name}.XXXXXX")"
      fi
      mkdir -p "$out"
      out="$(cd "$out" && pwd)"

      export COYOTE_NIX_XILINX_SHELL="''${COYOTE_NIX_XILINX_SHELL:-${xilinxShell}/bin/xilinx-shell}"
      export COYOTE_NIX_XILINX_SHARE_ROOT="''${COYOTE_NIX_XILINX_SHARE_ROOT:-${xilinxShareRoot}}"
      export COYOTE_NIX_XILINX_VERSION="${simXilinxVersion}"
      export COYOTE_NIX_NCURSES6_LIB="''${COYOTE_NIX_NCURSES6_LIB:-${pkgs.ncurses6}/lib/libtinfo.so.6}"
      export XDB_ROOT="$out/xdb"
      export XDB_SIM_WORKSPACE="$out/workspace"
      export XDB_SIM_SESSION="${name}-$$"

      step_name=""
      close_session() {
        ${xdb} sim close --force >/dev/null 2>&1 || true
      }
      fail() {
        echo "FAIL: ${board} loopback simulation: $1" >&2
        if [ -n "$step_name" ] && [ -s "$out/$step_name.err" ]; then
          tail -n 20 "$out/$step_name.err" >&2
        fi
        ${xdb} sim bundle --out "$out/bundle" >/dev/null 2>&1 || true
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
        if ! "$@" > "$out/$step_name.json" 2> "$out/$step_name.err"; then
          fail "$step_name failed"
        fi
      }
      # expect NAME DESCRIPTION JQ-FILTER: check NAME.json.
      expect() {
        if ! jq -e "$3" "$out/$1.json" >/dev/null; then
          fail "$2 (see $out/$1.json)"
        fi
      }

      echo "${name}: launching XSim (outputs in $out)"
      trap close_session EXIT
      step launch ${xdb} sim launch ${simPackage}

      # The testbench holds reset for 80 ns.
      step reset-run ${xdb} sim run 100 ns
      step reset ${xdb} sim assert-signal /tb_user/aresetn 1

      step magic ${xdb} sim service-csr read 0x000 --timeout 10
      expect magic 'service magic is not "QSC1"' '.value_hex == "0x31435351"'
      step csr-write ${xdb} sim service-csr write 0x100 0x123456789abcdef0
      step csr-readback ${xdb} sim service-csr read 0x100 --timeout 10
      expect csr-readback "service CSR 0x100 did not read back" \
        '.value_hex == "0x123456789abcdef0"'

      step write-input ${xdb} sim mem write host 0x1000 --hex ${syndrome}
      step clear-output ${xdb} sim mem write host 0x2000 --hex ${zeros}
      step transfer ${xdb} sim with-trace --transactions --for 2 us -- \
        xdb sim invoke local-transfer --src-addr 0x1000 --dst-addr 0x2000 --len 64
      step completed ${xdb} sim completed local-transfer --count 1 --timeout 10
      step output ${xdb} sim mem read host 0x2000 64
      expect output "returned record is not the loopback correction" \
        '.data_hex == "${correction}"'

      step status ${xdb} sim coyote-status
      expect status "Coyote simulation reported a protocol error" \
        '.last_protocol_error == ""'

      step_name=""
      step close ${xdb} sim close
      trap - EXIT

      # xdb does not report a testbench or RTL $fatal/$error; XSim logs it.
      if grep -E -h '^(Fatal|Error):' "$XDB_ROOT"/sessions/*/vivado.log > "$out/simulation-errors.txt"; then
        fail "the simulation reported errors: $(head -n 1 "$out/simulation-errors.txt")"
      fi

      echo "PASS: ${board} loopback simulation (magic QSC1, CSR readback, record returned as correction, 1 completion)"
      find "$out" -maxdepth 1 -name '*.err' -empty -delete
      if [ "$keep" = 0 ]; then
        rm -rf "$out"
      else
        echo "Outputs: $out"
      fi
    '';
  };

  check =
    pkgs.runCommand "${name}-check"
      {
        nativeBuildInputs = [
          app
          pkgs.jq
        ];
        __impureHostDeps = [ (toString xilinxShareRoot) ];
      }
      ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        ${name} --out "$TMPDIR/run"
        mkdir -p "$out"
        cp "$TMPDIR/run"/*.json ${simPackage}/qshell-simulation.json "$out/"
        # The runtime records the revisions it was built from.
        jq -e \
          --arg board '${board}' \
          --argjson revisions '${builtins.toJSON revisions}' \
          '
            .kind == "qshell-custom-application-simulation"
            and .board == $board
            and .residentServiceControlAbi == "qshell-control"
            and .revisions == $revisions
          ' "$out/qshell-simulation.json" >/dev/null
      '';
in
{
  inherit app check;
}
