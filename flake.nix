{
  description = "QShell host control plane and resident Coyote dynamic service";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    # Check-local compiler for Coyote's interface-sized queue parameters.
    verilator-nixpkgs.url = "github:NixOS/nixpkgs/0c88e1f2bdb93d5999019e99cb0e61e1fe2af4c5";
    flake-utils.url = "github:numtide/flake-utils";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    coyote = {
      url = "github:TUM-DSE/coyote/da26758d84e241b05ec2258974079d459f8417c6";
      flake = false;
    };
    coyote-nix = {
      url = "github:TUM-DSE/coyote-nix/d86ee5ef2adbb91310448b278f14890d402fa825";
      inputs.coyote.follows = "coyote";
      inputs.coyoteDriver.follows = "coyote";
      inputs.site.follows = "doctor-cluster-xilinx";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };

    xdb = {
      url = "github:taugoust/xdb/resident-service-simulation-control";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };

    doctor-cluster-xilinx.url = "github:TUM-DSE/doctor-cluster-xilinx/develop";

    # The R5 provider static checkpoint excludes the resident QShell service, so
    # the residual-forwarding R5 shell reuses the PL-mover shell's static build
    # (same Coyote and coyote-nix revisions).
    r5-mover-static = {
      url = "github:TUM-DSE/QShell/081b68a1bd87981b0506a9fa12bd6a8996fb4179";
      inputs.coyote.follows = "coyote";
      inputs.coyote-nix.follows = "coyote-nix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.doctor-cluster-xilinx.follows = "doctor-cluster-xilinx";
    };

    # Python environment of the windowed-decoding experiment
    # (tools/windowed-decoding/uv.lock: Stim, qLDPC, PyMatching).
    pyproject-nix = {
      url = "github:pyproject-nix/pyproject.nix/e3b599ca2e7fcf93d4edf65d7f19bbf6491724f3";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    uv2nix = {
      url = "github:pyproject-nix/uv2nix/7ae60727d4fc2e41aefd30da665e4f92ba8298f1";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.pyproject-nix.follows = "pyproject-nix";
    };
    pyproject-build-systems = {
      url = "github:pyproject-nix/build-system-pkgs/7c06967eca687f3482624250428cc12f43c92523";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.uv2nix.follows = "uv2nix";
      inputs.pyproject-nix.follows = "pyproject-nix";
    };
  };

  outputs =
    inputs@{ flake-utils, ... }:
    let
      # Coyote and the Xilinx tools only exist on x86_64-linux.
      systems = [ "x86_64-linux" ];
    in
    flake-utils.lib.eachSystem systems (
      system:
      let
        # Every building block of the outputs below, by name.
        q = inputs.nixpkgs.lib.fix (
          q:
          import ./nix/context.nix { inherit inputs system systems; }
          // import ./nix/sources.nix q
          // import ./nix/host.nix q
          // import ./nix/evaluation.nix q
          // import ./nix/shells.nix q
          // import ./nix/peer.nix q
          // import ./nix/coprocessor.nix q
          // import ./nix/module-timing.nix q
          // import ./nix/loopback-apps.nix q
          // import ./nix/simulation.nix q
          // import ./nix/quick-timecheck.nix q
          // import ./nix/examples.nix q
        );
      in
      {
        packages = import ./nix/packages.nix q;
        apps = import ./nix/apps.nix q;
        devShells = import ./nix/dev-shells.nix q;
        checks = import ./nix/tests q // {
          formatting = q.treefmtEval.config.build.check inputs.self;
        };
        legacyPackages = {
          inherit (q) examples;
          hardwareTests = import ./nix/hardware-tests.nix q;
        };
        lib = import ./nix/lib.nix q;
        formatter = q.treefmtEval.config.build.wrapper;
      }
    );

  nixConfig = {
    extra-sandbox-paths = [
      "/share/xilinx"
      "/bin/touch=/run/current-system/sw/bin/touch"
      "/bin/lscpu=/run/current-system/sw/bin/lscpu"
      "/usr/bin/lscpu=/run/current-system/sw/bin/lscpu"
    ];
  };
}
