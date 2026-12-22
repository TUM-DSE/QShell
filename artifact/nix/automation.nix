# Table 3 deployment-automation bench: the QShell host runtime of this branch
# drives the Verilator model of the resident QShell service (automation/).
{
  pkgs,
  qshell,
  coyote,
}:
let
  # Content-addressed copies, so that edits elsewhere in the repository do not
  # rebuild the bench.
  part = dir: builtins.path {
    path = "${qshell}/${dir}";
    name = "qshell-${dir}";
  };
  qshellHw = part "hw";
  qshellSrc = part "src";
  qshellInclude = part "include";
  hw = "${qshellHw}/src";
  rtl = [
    "${qshellHw}/tests/qshell_control_test_pkg.sv"
    "${coyote}/hw/hdl/pkg/axi_intf.sv"
    "${hw}/control/hdl/qshell_route_config.sv"
    "${hw}/control/hdl/qshell_frame_config.sv"
    "${hw}/shell/hdl/qshell_correction_ownership.sv"
    "${hw}/abi/hdl/qshell_record_first_beat.sv"
    "${hw}/control/hdl/qshell_control_target.sv"
    "${hw}/shell/hdl/qshell_event_counter_bank.sv"
    "${hw}/shell/hdl/qshell_latency_statistics.sv"
    "${hw}/shell/hdl/qshell_route_dispatcher.sv"
    "${hw}/shell/hdl/qshell_record_scheduler.sv"
    "${hw}/shell/hdl/qshell_round_router.sv"
    "${hw}/shell/hdl/qshell_correction_router.sv"
    "${hw}/shell/hdl/qshell_pauli_frame_store.sv"
    "${hw}/shell/hdl/qshell_pauli_frame_commit.sv"
    "${hw}/shell/hdl/qshell_dynamic_service.sv"
  ];
  # The production runtime; the Coyote resident-control transport is linked
  # but never opened.
  runtime = map (f: "${qshellSrc}/${f}") [
    "abi.cpp"
    "control.cpp"
    "registry.cpp"
    "admission_executor.cpp"
    "control_plane_driver.cpp"
    "decoder_catalog.cpp"
    "host_os.cpp"
    "reference_model.cpp"
  ];
  coyoteHost = map (f: "${coyote}/sw/src/${f}") [
    "cResidentServiceControl.cpp"
    "cCoprocessor.cpp"
  ];
in
pkgs.stdenv.mkDerivation {
  name = "qshell-artifact-automation-bench";
  dontUnpack = true;
  nativeBuildInputs = [
    pkgs.verilator
    pkgs.python3
    pkgs.nukeReferences
  ];
  buildPhase = ''
    runHook preBuild
    cp ${../automation}/control_top.sv ${../automation}/automation_bench.cpp .
    verilator --cc --exe --build -j $NIX_BUILD_CORES --top-module control_top \
      -Wno-fatal -Wno-MULTIDRIVEN --timing -O3 --x-assign fast --x-initial fast \
      -I${coyote}/hw/hdl/pkg -I${hw}/abi/hdl \
      -CFLAGS "-O2 -I${qshellInclude} -I${coyote}/sw/include -I${pkgs.nlohmann_json}/include" \
      ${toString rtl} control_top.sv automation_bench.cpp \
      ${toString runtime} ${toString coyoteHost} \
      -o automation-bench
    runHook postBuild
  '';
  installPhase = ''
    mkdir -p "$out/bin"
    cp obj_dir/automation-bench "$out/bin/"
    nuke-refs -e ${pkgs.stdenv.cc.libc} -e ${pkgs.lib.getLib pkgs.stdenv.cc.cc} "$out/bin/automation-bench"
    verilator --version > "$out/tool-version"
  '';
}
