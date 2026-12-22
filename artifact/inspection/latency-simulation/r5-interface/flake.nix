{
  inputs.tools.url = "path:/scratch/theo/qshell-project/.build/figure7-final-results-20260909/runtime";
  inputs.d3-service = { url = "path:/nix/store/5iz3j7hh7lbckawj3nv6cydi3f1lm8rz-microblossom-circuit-level-d3-r5-service-source"; flake = false; };
  inputs.d3-rust = { url = "path:/nix/store/qicks82mv571v1q6bzvph2rzvdfxqir7-microblossom-circuit-level-d3-r5-rust-service-model-library-0.1.0"; flake = false; };
  inputs.d3-hw = { url = "path:/nix/store/309hfc90a8ryk28qs7wpaf9d8bnilabr-microblossom-circuit-level-d3-qshell-coprocessor-app-hw-source"; flake = false; };
  inputs.d3-provider = { url = "path:/nix/store/66j1qzjsn6s1yz43wmaxl5zkc1i3shpn-source"; flake = false; };
  inputs.d9-service = { url = "path:/nix/store/phkid373gp2j3v13wrpai1dabvnm4lic-microblossom-circuit-level-d9-r5-service-source"; flake = false; };
  inputs.d9-rust = { url = "path:/nix/store/x1d2qr17pr9r0fy9n4kqxa8qcjbyg5v7-microblossom-circuit-level-d9-r5-rust-service-model-library-0.1.0"; flake = false; };
  inputs.d9-hw = { url = "path:/nix/store/fy6zd7zknbscigmjps08ib0vy13n5cjb-microblossom-circuit-level-d9-qshell-coprocessor-app-hw-source"; flake = false; };
  inputs.d9-provider = { url = "path:/nix/store/66j1qzjsn6s1yz43wmaxl5zkc1i3shpn-source"; flake = false; };
  outputs = inputs@{ tools, ... }: let
    system = "x86_64-linux";
    pkgs = tools.inputs.helios.inputs.nixpkgs.legacyPackages.${system};
    mk = d: let
      source = inputs."d${toString d}-service";
      rust = inputs."d${toString d}-rust";
      hw = inputs."d${toString d}-hw";
      provider = inputs."d${toString d}-provider";
    in pkgs.runCommand "r5-service-pl-d${toString d}" {
      nativeBuildInputs = [pkgs.verilator pkgs.gcc pkgs.gnumake pkgs.coreutils pkgs.python3];
    } ''
      mkdir -p $out/bin $out/evidence
      h=${hw}/src/microblossom/hdl
      p=${source}/coyote/sw/firmware/coprocessor
      for f in provider.c provider.h provider_internal.h provider_protocol.h; do cmp "$p/$f" "${provider}/sw/firmware/coprocessor/$f"; done
      cp ${source}/microblossom_graph_contract.h $out/evidence/
      cp ${source}/metadata/graph-service-contract.json $out/evidence/
      cp ${hw}/core-manifest.json $out/evidence/
      sha256sum ${source}/service.c "$p"/*.[ch] "$h"/* ${provider}/hw/hdl/coprocessor/r5_packet_queue_provider.sv ${./top.sv} ${./bench.cpp} ${rust}/lib/libmicroblossom_r5_service.a > $out/evidence/source-sha256.txt
      flags=""
      for i in $(seq 0 7); do flags="$flags -DCYT_PROVIDER_IDENTITY_WORD_$i=0"; done
      cc -O2 -std=c11 $flags -DMICROBLOSSOM_RUST_DECODER_LINKED=1 -DMICROBLOSSOM_SERVICE_MODEL=1 -I${source} -I"$p" -c ${source}/service.c -o service.o
      cc -O2 -std=c11 -I"$p" -c "$p/provider.c" -o provider.o
      verilator --version > $out/evidence/tool-version.txt
      verilator --cc --exe --assert -Wno-fatal --top-module tb --output-split 10000 --output-split-cfuncs 500 \
        -DMICROBLOSSOM_SIM_CLOCK_DIVIDER -DMICROBLOSSOM_VERSAL_HBM -I"$h" \
        -CFLAGS "-I${source} -I$p" \
        -LDFLAGS "$PWD/service.o $PWD/provider.o ${rust}/lib/libmicroblossom_r5_service.a -lpthread -ldl -lm -Wl,--wrap=cyt_provider_receive,--wrap=cyt_provider_send" \
        ${./top.sv} ${provider}/hw/hdl/coprocessor/r5_packet_queue_provider.sv \
        "$h"/*.sv "$h/MicroBlossomBus.v" ${./bench.cpp} \
        > $out/evidence/compile.log 2>&1 || { tail -80 $out/evidence/compile.log; exit 1; }
      make -C obj_dir -f Vtb.mk -j 8 OPT_FAST=-O0 OPT_SLOW=-O0 >> $out/evidence/compile.log 2>&1 || { tail -80 $out/evidence/compile.log; exit 1; }
      cp obj_dir/Vtb $out/bin/r5-service-pl
    '';
  in {
    packages.${system} = { d3 = mk 3; d9 = mk 9; };
    devShells.${system}.default = pkgs.mkShell { packages = [pkgs.python3 pkgs.jq]; };
  };
}
