# A check that builds Verilator testbenches from repository files and runs them.
{ pkgs, lib }:
{
  name,
  # Each build:
  #   files     sources in compile order: repository paths ("hw/...") or store paths
  #   top       top module (default "tb")
  #   mode      "binary" (default), "model" (C++ test bench with `--exe`) or "lint"
  #   flags     further Verilator arguments
  #   includes  include directories: repository paths or store paths
  #   runs      plusarg lists, one run of the built binary each (default one run)
  builds,
  # Repository files the builds include without compiling them (headers).
  headers ? [ ],
  verilator ? pkgs.verilator,
}:
let
  root = ../..;
  inRepository = file: !lib.hasPrefix "/" file;
  repositoryFiles = lib.filter inRepository (
    headers ++ lib.concatMap (build: build.files ++ build.includes or [ ]) builds
  );
  src = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.unions (map (file: root + "/${file}") (lib.unique repositoryFiles));
  };
  path = file: if inRepository file then "${src}/${file}" else file;
  modeFlags = {
    binary = [
      "--binary"
      "--timing"
    ];
    model = [
      "--cc"
      "--exe"
      "--build"
      "-CFLAGS"
      "-std=c++17 -I${src}/include"
    ];
    lint = [ "--lint-only" ];
  };
  command =
    index: build:
    let
      top = build.top or "tb";
      mode = build.mode or "binary";
      objects = "obj_${toString index}";
      arguments =
        modeFlags.${mode}
        ++ [
          "--top-module"
          top
          "-Wno-fatal"
          "--Mdir"
          objects
        ]
        ++ build.flags or [ ]
        ++ map (directory: "-I${path directory}") (build.includes or [ ])
        ++ map path build.files;
      runs = if mode == "lint" then [ ] else build.runs or [ [ ] ];
    in
    ''
      verilator -j "$NIX_BUILD_CORES" ${lib.escapeShellArgs arguments}
    ''
    + lib.concatMapStrings (plusargs: ''
      ./${objects}/V${top} ${lib.escapeShellArgs plusargs}
    '') runs;
in
pkgs.runCommand name {
  nativeBuildInputs = [
    verilator
    pkgs.stdenv.cc
    pkgs.python3
  ];
} (lib.concatImapStrings command builds + "touch $out\n")
