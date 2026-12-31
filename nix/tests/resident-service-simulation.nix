# XSim session of the resident service's control registers through xdb.
q:
let
  inherit (q)
    coyoteRevision
    doctor
    pkgs
    qshellBoards
    qshellSimulationPackages
    qshellXdbU280
    tools
    xdbRevision
    xilinxShareRoot
    ;

  residentServiceControlSimulationCheck =
    pkgs.runCommand "qshell-u280-resident-service-control-simulation-check"
      {
        nativeBuildInputs = [
          tools.vivado
          doctor.xilinxShell
          pkgs.jq
          qshellXdbU280
        ];
        COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
        COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
        COYOTE_NIX_XILINX_VERSION = qshellBoards.u280.simXilinxVersion;
        COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
        __impureHostDeps = [ (toString xilinxShareRoot) ];
      }
      ''
        set -euo pipefail
        mkdir -p "$out" "$TMPDIR/home" "$TMPDIR/xdb" "$TMPDIR/workspace"
        export HOME="$TMPDIR/home"
        export XDB_ROOT="$TMPDIR/xdb"
        export XDB_SIM_WORKSPACE="$TMPDIR/workspace"
        export XDB_SIM_SIMSET=sim_1
        export XDB_SIM_TOP=tb_user
        export XDB_SIM_MODE=behavioral
        export XDB_SIM_SESSION=qshell-resident-service-control-check

        cleanup() {
          qshell-xdb-u280 sim close --force >/dev/null 2>&1 || true
        }
        trap cleanup EXIT

        if ! qshell-xdb-u280 --debug sim launch \
          ${qshellSimulationPackages.qshell-u280-service-sim} \
          > "$out/launch.json"; then
          find "$XDB_SIM_WORKSPACE" "$XDB_ROOT" -type f \
            \( -name '*.log' -o -name '*.jou' \) -print \
            -exec tail -n 200 '{}' \;
          exit 1
        fi

        qshell-xdb-u280 sim run 100 ns > "$out/reset-run.json"
        qshell-xdb-u280 sim service-csr read 0x000 --timeout 10 \
          > "$out/magic.json"
        jq -e \
          '.space == "resident-service" and .addr == 0 and .value == 826495825' \
          "$out/magic.json" >/dev/null

        qshell-xdb-u280 sim service-csr write \
          0x100 0x123456789abcdef0 > "$out/write.json"
        qshell-xdb-u280 sim service-csr read 0x100 --timeout 10 \
          > "$out/readback.json"
        jq -e \
          '.space == "resident-service" and .addr == 256 and .value_hex == "0x123456789abcdef0"' \
          "$out/readback.json" >/dev/null

        cp ${qshellSimulationPackages.qshell-u280-service-sim}/qshell-simulation.json \
          "$out/qshell-simulation.json"
        jq -e \
          --arg coyoteRevision '${coyoteRevision}' \
          --arg xdbRevision '${xdbRevision}' \
          '
            .kind == "qshell-custom-application-simulation"
            and .board == "u280"
            and .applicationSourceDirs == ["src/app/service"]
            and .revisions.coyote == $coyoteRevision
            and .revisions.xdb == $xdbRevision
          ' "$out/qshell-simulation.json" >/dev/null

        qshell-xdb-u280 sim coyote-status > "$out/coyote-status.json"
        jq -e '
          .supported_csr_spaces == ["application", "resident-service"]
          and .last_protocol_error == ""
        ' "$out/coyote-status.json" >/dev/null
        qshell-xdb-u280 sim provenance > "$out/provenance.json"
        qshell-xdb-u280 sim bundle --out "$out/bundle" >/dev/null
        test -s "$out/provenance.json"
        test -s "$out/bundle/manifest.json"

        cleanup
        trap - EXIT
      '';
in
{
  inherit
    residentServiceControlSimulationCheck
    ;
}
