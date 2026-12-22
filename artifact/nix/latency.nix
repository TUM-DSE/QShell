# Fig. 7 native-vs-wrapped latency benches, all Verilator.
#
# Every lane simulates the exact RTL of the submitted measurement. The source
# trees are rebuilt from Git through the flakes that produced them; each tree is
# checked against the digest recorded with the submitted data
# (reference/figure7_latency.json, hardware_tree_sha256) before a model is built.
{
  pkgs,
  helios,
  microblossomV80D3,
  microblossomHost,
  microblossomR5,
  microblossomD9Rev,
  microblossomR5Rev,
}:
let
  inherit (pkgs) lib;
  system = "x86_64-linux";
  bench = ../latency;

  # A flake evaluated from its source tree without Git metadata (`path:`), and
  # one evaluated at a Git revision. The submitted sources were produced both
  # ways, and some derivations record the revision, so each lane uses the form
  # that reproduces its recorded tree.
  pathFlake =
    src:
    builtins.getFlake "path:${builtins.unsafeDiscardStringContext src.outPath}?narHash=${src.narHash}";
  gitFlake = rev: builtins.getFlake "github:taugoust/micro-blossom/${rev}";

  heliosApps = (pathFlake helios).packages.${system};
  microV80D3 = (pathFlake microblossomV80D3).packages.${system};
  microV80D9 = (gitFlake microblossomD9Rev).packages.${system};
  microHost = pathFlake microblossomHost;
  r5Path = pathFlake microblossomR5;
  r5Git = (gitFlake microblossomR5Rev).packages.${system};

  treeDigest = pkgs.writeText "tree-digest.py" ''
    import hashlib, json, os, sys
    from pathlib import Path
    root = Path(sys.argv[1])
    files = {}
    for directory, _, names in os.walk(root, followlinks=True):
        for name in names:
            path = Path(directory) / name
            files[str(path.relative_to(root))] = hashlib.sha256(path.read_bytes()).hexdigest()
    print(hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest())
  '';

  # Recorded digests of the submitted simulation sources.
  digests = {
    helios-u280-d3 = "fae0d7668d63b7b225e2d05615b3b990e51bc3d7f073f185358744f74240b4bf";
    helios-v80-d3 = "1771dcd56f074233279b5c109fdc529370aba8ba11c5cb1317e256a31711baa1";
    helios-v80-d9 = "dde3a1019c0502dd4d182da35b1f890dc7616079a68a83f8f7d34ae82fcb8c93";
    micro-u280-d3 = "67e8f7896c99a87a76f1f269fe333744bac4346338a43bdc8171f9af7036bc56";
    micro-v80-d3 = "ed1b31d694cec1c0eb9bf05f0946ec57f1c0decbb2ce7282bee221b625d71743";
    micro-v80-d9 = "2f282a410926e2f288d498c92f753af8f38854f9d79a4a1afdb46ae1f114e610";
  };

  # Copy a source tree and fail unless it has the recorded digest.
  checked =
    name: src: edit:
    pkgs.runCommand "fig7-source-${name}" { nativeBuildInputs = [ pkgs.python3 ]; } ''
      cp -r ${src} "$out"
      chmod -R u+w "$out"
      cd "$out"
      ${edit}
      digest=$(python3 ${treeDigest} "$out")
      if [ "$digest" != ${digests.${name}} ]; then
        echo "${name}: source digest $digest, expected ${digests.${name}}" >&2
        exit 1
      fi
    '';

  # The U280 images were built against QShell 750a44f with the frame-store
  # timing patch; their trees differ from the V80 d=3 trees only in the QShell
  # ABI header (latency/abi-u280) and, for MicroBlossom, the recorded revision.
  u280Abi = "${bench}/abi-u280/qshell_abi_generated.svh";
  sources = {
    helios-v80-d3 = checked "helios-v80-d3" heliosApps.helios-d3-circuit-qshell-v80-app.coyoteTwoStage.hardwareSource "";
    helios-v80-d9 =
      checked "helios-v80-d9"
        heliosApps.helios-d9-circuit-qshell-v80-app-recurrence-group-locality-nonstrict.coyoteTwoStage.hardwareSource
        "";
    helios-u280-d3 =
      checked "helios-u280-d3" heliosApps.helios-d3-circuit-qshell-v80-app.coyoteTwoStage.hardwareSource
        ''
          for d in src/abi/hdl src/qshell/hdl; do
            rm "$d/00_qshell_pkg.sv" "$d/qshell_abi.svh"
            cp ${u280Abi} "$d/qshell_abi_generated.svh"
          done
        '';
    micro-v80-d3 = checked "micro-v80-d3" microV80D3.microblossom-circuit-level-d3-qshell-app-hw-source "";
    micro-v80-d9 = checked "micro-v80-d9" microV80D9.microblossom-circuit-level-d9-qshell-app-hw-source "";
    micro-u280-d3 =
      checked "micro-u280-d3" microV80D3.microblossom-circuit-level-d3-qshell-app-hw-source
        ''
          cp ${u280Abi} src/microblossom/hdl/qshell_abi_generated.svh
          substituteInPlace core-manifest.json \
            --replace-fail '"qshellRevision": "fdb099f2d698535f185e90bff98e7d7987f5d969"' \
                           '"qshellRevision": "750a44f5a3b30b285434575d20446d44e2829b02-dirty"'
        '';
  };

  graphs = {
    "3" = "${microHost.packages.${system}.microblossom-circuit-level-d3-graph}/share/microblossom/fixtures/circuit-level-d3-v1/graph.json";
    "9" = "${microHost.packages.${system}.microblossom-circuit-level-d9-graph}/share/microblossom/fixtures/circuit-level-d9-v1/graph.json";
  };

  # Helios: native and QSH2-wrapped decoder side by side, directed workloads.
  heliosModel =
    name: distance:
    let
      h = "${sources.${name}}/src/qshell/hdl";
    in
    pkgs.runCommand "fig7-${name}"
      {
        nativeBuildInputs = [
          pkgs.verilator
          pkgs.gnumake
          pkgs.stdenv.cc
          pkgs.python3
          pkgs.findutils
          pkgs.nukeReferences
        ];
      }
      ''
        files=$(find ${h}/design -type f \( -name '*.v' -o -name '*.sv' \) | sort)
        verilator --binary --timing --assert -Wno-fatal -Wno-lint -Wno-style \
          --build-jobs $NIX_BUILD_CORES --output-split 20000 --output-split-cfuncs 1000 \
          --top-module tb -DDISTANCE=${toString distance} \
          -I${h} -I${h}/parameters -I${h}/design/pe -I${h}/design/stage_controller \
          -I${h}/design/channels -I${h}/design/generics -I${h}/design/wrappers \
          ${bench}/helios/types.sv ${bench}/helios/helios_latency_tb.sv $files \
          ${h}/helios_coyote_wrapper.sv ${h}/helios_qshell_wrapper.sv
        mkdir -p "$out/bin"
        cp obj_dir/Vtb "$out/bin/${name}"
        nuke-refs -e ${pkgs.stdenv.cc.libc} -e ${lib.getLib pkgs.stdenv.cc.cc} "$out/bin/${name}"
        verilator --version > "$out/tool-version"
      '';

  # MicroBlossom host-driven: native MBQ1 core and QSH2 application driven by
  # the Rust primal through a binary bridge.
  microModel =
    name: board:
    let
      src = sources.${name};
      h = "${src}/src/microblossom/hdl";
    in
    pkgs.runCommand "fig7-${name}"
      {
        nativeBuildInputs = [
          pkgs.verilator
          pkgs.gnumake
          pkgs.stdenv.cc
          pkgs.python3
          pkgs.nukeReferences
        ];
      }
      ''
        python3 -c 'import json; m=json.load(open("${src}/core-manifest.json")); print("localparam logic [255:0] GRAPH_ID = 256"+chr(39)+"h"+bytes.fromhex(m["graphSha256"])[::-1].hex()+";")' > graph.svh
        verilator --cc --exe --build -j $NIX_BUILD_CORES --assert --top-module tb -Wno-fatal \
          -DMICROBLOSSOM_SIM_CLOCK_DIVIDER ${lib.optionalString (board == "v80") "-DMICROBLOSSOM_VERSAL_HBM"} \
          -I${h} -I$PWD --Mdir obj_dir \
          ${bench}/microblossom/micro_top.sv ${h}/*.sv ${h}/MicroBlossomBus.v \
          ${bench}/microblossom/micro_bridge.cpp > compile.log 2>&1 || { tail -100 compile.log; exit 1; }
        mkdir -p "$out/bin"
        cp obj_dir/Vtb "$out/bin/${name}"
        nuke-refs -e ${pkgs.stdenv.cc.libc} -e ${lib.getLib pkgs.stdenv.cc.cc} "$out/bin/${name}"
        cp ${src}/core-manifest.json "$out/core-manifest.json"
        verilator --version > "$out/tool-version"
      '';

  # Rust primal of the submitted measurement, with its matched-workload main.
  host =
    microHost.packages.${system}.microblossom-host.overrideAttrs
      (old: {
        src = pkgs.runCommand "microblossom-matched-primal-source" { } ''
          cp -r ${old.src} "$out"
          chmod -R u+w "$out"
          cp ${bench}/microblossom/micro_host.rs "$out/src/cpu/blossom/src/bin/microblossom_d3_qshell_coyote.rs"
        '';
      });

  # MicroBlossom V80-R5: provider and accelerator RTL driven by the production
  # C service and Rust primal compiled for the host (no ARM instructions).
  r5Model =
    distance:
    let
      d = toString distance;
      source =
        if distance == 3 then
          r5Path.packages.${system}.microblossom-circuit-level-d3-r5-service-source
        else
          r5Git.microblossom-circuit-level-d9-r5-service-source;
      rust =
        if distance == 3 then
          r5Path.packages.${system}.microblossom-circuit-level-d3-r5-rust-service-model-library
        else
          r5Git.microblossom-circuit-level-d9-r5-rust-service-model-library;
      hw = r5Path.packages.${system}."microblossom-circuit-level-d${d}-qshell-coprocessor-app-hw-source";
      provider = r5Path.inputs.coyote;
    in
    pkgs.runCommand "fig7-micro-v80-r5-d${d}"
      {
        nativeBuildInputs = [
          pkgs.verilator
          pkgs.gnumake
          pkgs.stdenv.cc
          pkgs.python3
          pkgs.nukeReferences
        ];
        passthru = { inherit hw; };
      }
      ''
        h=${hw}/src/microblossom/hdl
        p=${source}/coyote/sw/firmware/coprocessor
        for f in provider.c provider.h provider_internal.h provider_protocol.h; do
          cmp "$p/$f" "${provider}/sw/firmware/coprocessor/$f"
        done
        flags=""
        for i in $(seq 0 7); do flags="$flags -DCYT_PROVIDER_IDENTITY_WORD_$i=0"; done
        cc -O2 -std=c11 $flags -DMICROBLOSSOM_RUST_DECODER_LINKED=1 -DMICROBLOSSOM_SERVICE_MODEL=1 \
          -I${source} -I"$p" -c ${source}/service.c -o service.o
        cc -O2 -std=c11 -I"$p" -c "$p/provider.c" -o provider.o
        verilator --cc --exe --assert -Wno-fatal --top-module tb --output-split 10000 --output-split-cfuncs 500 \
          -DMICROBLOSSOM_SIM_CLOCK_DIVIDER -DMICROBLOSSOM_VERSAL_HBM -I"$h" \
          -CFLAGS "-I${source} -I$p" \
          -LDFLAGS "$PWD/service.o $PWD/provider.o ${rust}/lib/libmicroblossom_r5_service.a -lpthread -ldl -lm -Wl,--wrap=cyt_provider_receive,--wrap=cyt_provider_send" \
          ${bench}/r5/r5_top.sv ${provider}/hw/hdl/coprocessor/r5_packet_queue_provider.sv \
          "$h"/*.sv "$h/MicroBlossomBus.v" ${bench}/r5/r5_bench.cpp > compile.log 2>&1 \
          || { tail -80 compile.log; exit 1; }
        make -C obj_dir -f Vtb.mk -j $NIX_BUILD_CORES OPT_FAST=-O0 OPT_SLOW=-O0 >> compile.log 2>&1 \
          || { tail -80 compile.log; exit 1; }
        mkdir -p "$out/bin"
        cp obj_dir/Vtb "$out/bin/micro-v80-r5-d${d}"
        nuke-refs -e ${pkgs.stdenv.cc.libc} -e ${lib.getLib pkgs.stdenv.cc.cc} "$out/bin/micro-v80-r5-d${d}"
        verilator --version > "$out/tool-version"
      '';

  # Store path of a lane's RTL source, recorded for provenance. The image does
  # not carry the sources; the models were built from them after the digest check.
  provenance = src: builtins.unsafeDiscardStringContext "${src}";

  lanes = {
    helios-u280-d3 = {
      kind = "helios";
      family = "Helios";
      board = "U280";
      distance = 3;
      simulator = "${heliosModel "helios-u280-d3" 3}/bin/helios-u280-d3";
      source = provenance sources.helios-u280-d3;
      source_digest = digests.helios-u280-d3;
    };
    helios-v80-d3 = {
      kind = "helios";
      family = "Helios";
      board = "V80";
      distance = 3;
      simulator = "${heliosModel "helios-v80-d3" 3}/bin/helios-v80-d3";
      source = provenance sources.helios-v80-d3;
      source_digest = digests.helios-v80-d3;
    };
    helios-v80-d9 = {
      kind = "helios";
      family = "Helios";
      board = "V80";
      distance = 9;
      simulator = "${heliosModel "helios-v80-d9" 9}/bin/helios-v80-d9";
      source = provenance sources.helios-v80-d9;
      source_digest = digests.helios-v80-d9;
    };
    micro-u280-d3 = {
      kind = "micro";
      family = "MicroBlossom";
      board = "U280";
      distance = 3;
      simulator = "${microModel "micro-u280-d3" "u280"}/bin/micro-u280-d3";
      manifest = "${microModel "micro-u280-d3" "u280"}/core-manifest.json";
      source = provenance sources.micro-u280-d3;
      source_digest = digests.micro-u280-d3;
      graph = graphs."3";
    };
    micro-v80-d3 = {
      kind = "micro";
      family = "MicroBlossom";
      board = "V80";
      distance = 3;
      simulator = "${microModel "micro-v80-d3" "v80"}/bin/micro-v80-d3";
      manifest = "${microModel "micro-v80-d3" "v80"}/core-manifest.json";
      source = provenance sources.micro-v80-d3;
      source_digest = digests.micro-v80-d3;
      graph = graphs."3";
    };
    micro-v80-d9 = {
      kind = "micro";
      family = "MicroBlossom";
      board = "V80";
      distance = 9;
      simulator = "${microModel "micro-v80-d9" "v80"}/bin/micro-v80-d9";
      manifest = "${microModel "micro-v80-d9" "v80"}/core-manifest.json";
      source = provenance sources.micro-v80-d9;
      source_digest = digests.micro-v80-d9;
      graph = graphs."9";
    };
    micro-v80-r5-d3 = {
      kind = "r5";
      family = "MicroBlossom";
      board = "V80-R5";
      distance = 3;
      simulator = "${r5Model 3}/bin/micro-v80-r5-d3";
      source = provenance (r5Model 3).hw;
      graph = graphs."3";
    };
    micro-v80-r5-d9 = {
      kind = "r5";
      family = "MicroBlossom";
      board = "V80-R5";
      distance = 9;
      simulator = "${r5Model 9}/bin/micro-v80-r5-d9";
      source = provenance (r5Model 9).hw;
      graph = graphs."9";
    };
  };
in
pkgs.writeTextFile {
  name = "qshell-artifact-latency-lanes";
  destination = "/share/qshell-artifact/latency-lanes.json";
  text = builtins.toJSON {
    host = "${host}/bin/microblossom_d3_qshell_coyote";
    inherit lanes;
  };
}
