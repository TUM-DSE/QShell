# App outputs.
q:
let
  inherit (q)
    formatContracts
    mkApp
    qshellEvaluation
    qshellHost
    qshellXdbU280
    qshellXdbV80
    quickTimecheckScripts
    reconfigureApp
    simLoopback
    tools
    updateGeneratedAbi
    xdb
    ;

in
{
  default = {
    type = "app";
    program = "${qshellHost}/bin/qshell";
    meta.description = "Run the QShell host-side CLI";
  };

  qshell = {
    type = "app";
    program = "${qshellHost}/bin/qshell";
    meta.description = "Run the QShell host-side CLI";
  };

  qshell-evaluate = {
    type = "app";
    program = "${qshellEvaluation}/bin/qshell-evaluate";
    meta.description = "Run the QShell trace-driven evaluator";
  };

  update-generated-abi = {
    type = "app";
    program = "${updateGeneratedAbi}/bin/update-generated-abi";
    meta.description = "Regenerate checked QShell ABI constants and fixtures";
  };

  format-contracts = {
    type = "app";
    program = "${formatContracts}/bin/format-contracts";
    meta.description = "Format QShell contract sources with pinned clang-format";
  };

  program-cli = mkApp tools.program-cli "program-cli";
  deploy-hw = mkApp tools.deploy-hw "deploy-hw";
  unload-driver = mkApp tools.unload-driver "unload-driver";
  hot-reset = mkApp tools.hot-reset "hot-reset";
  insert-driver = mkApp tools.insert-driver "insert-driver";
  reconfigure-app = mkApp reconfigureApp "reconfigure-app";
  set-hugepages = mkApp tools.set-hugepages "set-hugepages";
  vivado = mkApp tools.vivado "vivado";
  hw_server = mkApp tools.hw_server "hw_server";
  vitis_hls = mkApp tools.vitis_hls "vitis_hls";
  quick-timecheck-u280 = mkApp quickTimecheckScripts.u280 "quick-timecheck-u280";
  quick-timecheck-v80 = mkApp quickTimecheckScripts.v80 "quick-timecheck-v80";
  quick-timecheck-v80-r5 = mkApp quickTimecheckScripts.v80-r5 "quick-timecheck-v80-r5";
  xdb = mkApp qshellXdbU280 "qshell-xdb-u280";
  xdb-u280 = mkApp qshellXdbU280 "qshell-xdb-u280";
  xdb-v80 = mkApp qshellXdbV80 "qshell-xdb-v80";
  sim-loopback-u280 = mkApp simLoopback.u280.app "sim-loopback-u280";
  sim-loopback-v80 = mkApp simLoopback.v80.app "sim-loopback-v80";
}
