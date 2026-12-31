# Shared values of every QShell output: nixpkgs, input revisions, the site's
# Xilinx context and the coyote-nix tools.
{
  inputs,
  system,
  systems,
}:
let
  inherit (inputs) nixpkgs coyote xdb;
  coyoteNix = inputs."coyote-nix";
  doctorClusterXilinx = inputs."doctor-cluster-xilinx";

  lib = nixpkgs.lib;
  pkgs = nixpkgs.legacyPackages.${system};
  # Check-local compiler for Coyote's interface-sized queue parameters.
  coyotePathVerilator = inputs."verilator-nixpkgs".legacyPackages.${system}.verilator;

  coyoteRoot = coyote;
  inputRevision =
    input:
    if input ? rev then
      input.rev
    else if input ? dirtyRev then
      input.dirtyRev
    else
      "dirty";

  doctor = doctorClusterXilinx.lib.mkXilinxContext { inherit pkgs system; };
  xilinxShareRoot = doctor.xilinxShareRoot;
  boardFacts = doctorClusterXilinx.lib.hosts;
  tools = coyoteNix.lib.mkTools {
    inherit
      pkgs
      coyoteRoot
      xilinxShareRoot
      boardFacts
      ;
    platforms = systems;
  };
in
{
  inherit
    inputs
    system
    systems
    coyote
    coyoteNix
    xdb
    lib
    pkgs
    coyotePathVerilator
    coyoteRoot
    inputRevision
    doctor
    xilinxShareRoot
    boardFacts
    tools
    ;
  qshellRevision = inputRevision inputs.self;
  coyoteRevision = inputRevision coyote;
  coyoteNixRevision = inputRevision coyoteNix;
  xdbRevision = inputRevision xdb;

  # The same tools with the Vivado 2025.1 xilplmi sparse-IPI repair declared as
  # tool data. Only the R5 shell image stage uses it (mkQshellV80CoprocessorShell).
  plmTools = coyoteNix.lib.mkTools {
    inherit pkgs coyoteRoot xilinxShareRoot;
    platforms = systems;
    toolDataOverlay = {
      version = "2025.1";
      root = coyoteNix.packages.${system}.xilplmi-sparse-ipi-tool-data;
    };
  };
  coyoteSourceChecks = coyoteNix.lib.mkCoyoteSourceChecks {
    inherit pkgs coyoteRoot;
  };
  mkApp = coyoteNix.lib.mkApp;
  # The isolated per-platform drivers (coyote_driver_versal,
  # coyote_driver_ultrascale_plus). driverVariant = "legacy" builds
  # coyote_driver.
  coyoteDriverPackages = coyoteNix.lib.mkCoyoteDriverPackages {
    inherit pkgs coyoteRoot;
    inherit (doctor) driverKernels targetPlatforms;
    driverVariant = combo: combo.targetPlatform;
  };
  reconfigureApp = tools.reconfigure-app;
  treefmtEval = inputs.treefmt-nix.lib.evalModule pkgs ./treefmt.nix;

  windowedDecoding = import ./windowed-decoding.nix {
    inherit pkgs lib coyoteRoot;
    inherit (inputs) uv2nix;
    pyproject-nix = inputs."pyproject-nix";
    pyproject-build-systems = inputs."pyproject-build-systems";
  };
}
