{
  description = "QShell host-side control-plane components";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    { nixpkgs, flake-utils, ... }:
    let
      linuxSystems = builtins.filter (
        system: builtins.match ".*-linux" system != null
      ) flake-utils.lib.defaultSystems;
    in
    flake-utils.lib.eachSystem linuxSystems (
      system:
      let
        lib = nixpkgs.lib;
        pkgs = nixpkgs.legacyPackages.${system};

        qshellHost = pkgs.stdenv.mkDerivation {
          pname = "qshell-host";
          version = "0.1.0";
          src = ./.;

          nativeBuildInputs = [
            pkgs.cmake
            pkgs.ninja
            pkgs.pkg-config
          ];

          cmakeFlags = [
            "-GNinja"
            "-DQSHELL_BUILD_CLI=ON"
            "-DBUILD_TESTING=ON"
          ];

          doCheck = true;
          checkPhase = ''
            runHook preCheck
            ctest --output-on-failure
            runHook postCheck
          '';

          meta = {
            description = "QShell host-side control-plane library and CLI";
            mainProgram = "qshell";
            platforms = lib.platforms.linux;
          };
        };
      in
      {
        packages = {
          default = qshellHost;
          qshell-host = qshellHost;
        };

        apps = {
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
        };

        devShells.default = pkgs.mkShell {
          packages = [
            pkgs.cmake
            pkgs.ninja
            pkgs.pkg-config
            pkgs.stdenv.cc
            pkgs.clang-tools
            pkgs.gdb
          ];
        };

        checks = {
          cpp-tests = qshellHost;
        };

        formatter = pkgs.nixfmt-rfc-style;
      }
    );
}
