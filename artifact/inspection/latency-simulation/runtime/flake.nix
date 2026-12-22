{
  inputs.helios.url = "path:/nix/store/dib20a85fkw6566zxjv9z3fz64n00myk-source";
  inputs.micro.url = "path:/nix/store/jjcihb6khkykvsplfk2grf42h85b7pw8-source";
  inputs.helios-u280-d3-source = { url = "path:/nix/store/fn0nhwnb1lgypc0dvc95cbq9krfs1lj0-helios-qshell-circuit-hw-src-d3"; flake = false; };
  inputs.helios-v80-d3-source = { url = "path:/nix/store/4fkxy9nzq0nhf4a9snda7msj5link2sj-helios-qshell-circuit-hw-src-d3"; flake = false; };
  inputs.helios-v80-d9-source = { url = "path:/nix/store/y7si710sya4nxr04qkin94la19k8y9r4-helios-qshell-circuit-hw-src-d9"; flake = false; };
  inputs.micro-u280-d3-source = { url = "path:/nix/store/jnxvaih9p95pyqlfknyiwk0hr26wjrhr-microblossom-circuit-level-d3-qshell-app-hw-source-v1"; flake = false; };
  inputs.micro-v80-d3-source = { url = "path:/nix/store/g4q03bcfxyfp9rjh9djd3h6s611b7zba-microblossom-circuit-level-d3-qshell-app-hw-source-v1"; flake = false; };
  inputs.micro-v80-d9-source = { url = "path:/nix/store/9455pswwc20aj2782pfjqa9a96z6zjwr-microblossom-circuit-level-d9-qshell-app-hw-source-v1"; flake = false; };
  outputs = inputs@{ helios, micro, ... }:
    let
      system = "x86_64-linux";
      pkgs = helios.inputs.nixpkgs.legacyPackages.${system};
      vivado = helios.packages.${system}.vivado;
      host = micro.packages.${system}.microblossom-host.overrideAttrs (old: {
        src = pkgs.runCommand "microblossom-matched-primal-source" {} ''
          cp -r ${old.src} "$out"
          chmod -R u+w "$out"
          cp ${./micro-host.rs} "$out/src/cpu/blossom/src/bin/microblossom_d3_qshell_coyote.rs"
        '';
      });
      mkMicro = {source, board, distance}: pkgs.runCommand "micro-matched-${board}-d${toString distance}" {
        nativeBuildInputs = [ pkgs.verilator pkgs.gnumake pkgs.gcc pkgs.python3 pkgs.jq ];
      } ''
        h=${source}/src/microblossom/hdl
        mkdir -p $out/bin $out/evidence
        cp ${source}/core-manifest.json $out/evidence/
        python -c 'import json; m=json.load(open("${source}/core-manifest.json")); print("localparam logic [255:0] GRAPH_ID = 256"+chr(39)+"h"+bytes.fromhex(m["graphSha256"])[::-1].hex()+";")' > graph.svh
        sha256sum "$h"/* ${./micro-top.sv} ${./micro-bridge.cpp} > $out/evidence/source-sha256.txt
        verilator --version > $out/evidence/tool-version.txt
        verilator --cc --exe --build -j 8 --assert --top-module tb -Wno-fatal \
          -DMICROBLOSSOM_SIM_CLOCK_DIVIDER ${if board == "v80" then "-DMICROBLOSSOM_VERSAL_HBM" else ""} \
          -I"$h" -I"$PWD" --Mdir obj_dir \
          ${./micro-top.sv} "$h"/*.sv "$h/MicroBlossomBus.v" ${./micro-bridge.cpp} \
          > $out/evidence/compile.log 2>&1 || { tail -100 $out/evidence/compile.log; exit 1; }
        cp obj_dir/Vtb $out/bin/micro-matched-bridge
      '';
      mkHelios = {source, distance, board, version, part}: pkgs.writeShellApplication {
        name = "matched-helios-${board}-d${toString distance}";
        runtimeInputs = [ vivado pkgs.coreutils pkgs.findutils pkgs.gnugrep ];
        text = ''
          root="$1"
          mkdir -p "$root"
          h=${source}/src/qshell/hdl
          printf '%s\n' ${./types.sv} ${./helios-tb.sv} > "$root/files.txt"
          find "$h/design" -type f \( -name '*.v' -o -name '*.sv' \) | sort >> "$root/files.txt"
          printf '%s\n' "$h/helios_coyote_wrapper.sv" "$h/helios_qshell_wrapper.sv" >> "$root/files.txt"
          xargs sha256sum < "$root/files.txt" > "$root/SOURCE-SHA256SUMS"
          export COYOTE_NIX_XILINX_VERSION=${version}
          cd "$root"
          vivado -version > tool-version.txt
          vivado -mode batch -nojournal -log "$root/vivado.log" -source ${./helios-sim.tcl} -tclargs "$root" "$h" ${toString distance} ${part} | tee samples.log
          grep -q '^MATCHED_HELIOS_BOUNDARIES_PASS' samples.log
          test "$(grep -c '^SAMPLE ' samples.log)" = ${if distance == 3 then "12" else "6"}
        '';
      };
    in {
      packages.${system} = {
        micro-host = host;
        micro-u280-d3 = mkMicro { source=inputs.micro-u280-d3-source; distance=3; board="u280"; };
        micro-v80-d3 = mkMicro { source=inputs.micro-v80-d3-source; distance=3; board="v80"; };
        micro-v80-d9 = mkMicro { source=inputs.micro-v80-d9-source; distance=9; board="v80"; };
        helios-u280-d3 = mkHelios { source=inputs.helios-u280-d3-source; distance=3; board="u280"; version="2023.2"; part="xcu280-fsvh2892-2L-e"; };
        helios-v80-d3 = mkHelios { source=inputs.helios-v80-d3-source; distance=3; board="v80"; version="2025.1"; part="xcv80-lsva4737-2MHP-e-S"; };
        helios-v80-d9 = mkHelios { source=inputs.helios-v80-d9-source; distance=9; board="v80"; version="2025.1"; part="xcv80-lsva4737-2MHP-e-S"; };
      };
      devShells.${system}.default = pkgs.mkShell { packages = [pkgs.python3 pkgs.jq pkgs.verilator pkgs.gnumake pkgs.gcc vivado]; };
    };
}
