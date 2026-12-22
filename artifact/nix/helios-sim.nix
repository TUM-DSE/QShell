# Verilator model of the Helios d=9 circuit-level decoder with the
# finite-memory (closed temporal boundary) graph used in the evaluation.
{
  pkgs,
  helios,
  distance,
}:
let
  d = toString distance;
  source = pkgs.runCommand "helios-finite-memory-src-d${d}" { nativeBuildInputs = [ pkgs.patch ]; } ''
    mkdir -p work
    cp -r ${helios}/hw work/
    chmod -R u+w work
    (cd work && patch -p1 --no-backup-if-mismatch < ${../helios/finite-memory.patch})
    mkdir -p "$out"
    cp -r work/hw/src/hdl/helios/. "$out/"
    chmod -R u+w "$out"
    cp -r work/hw/src/hdl/helios_variants/circuit_level_noise/. "$out/"
    # Same generated configuration as helios-coyote's mkHeliosHwSource.
    cat > "$out/helios_config.svh" <<'CFG'
    `ifndef HELIOS_CONFIG_SVH
    `define HELIOS_CONFIG_SVH

    `define HELIOS_CODE_DISTANCE ${d}
    `define HELIOS_GRID_WIDTH_X ${toString (distance + 1)}
    `define HELIOS_GRID_WIDTH_Z ${toString ((distance - 1) / 2)}
    `define HELIOS_GRID_WIDTH_U ${d}
    `define HELIOS_NOISE_MODEL_CIRCUIT 1

    `endif
    CFG
  '';
  bench = "helios_finite_memory_tb";
in
pkgs.runCommand "helios-finite-memory-d${d}-sim"
  {
    nativeBuildInputs = [
      pkgs.gnumake
      pkgs.stdenv.cc
      pkgs.verilator
    ];
    passthru = { inherit source; };
    meta.mainProgram = "helios-finite-memory-sim";
  }
  ''
    root=${source}
    verilator --binary --timing --assert --build-jobs $NIX_BUILD_CORES -Wno-fatal \
      -DHELIOS_FINITE_MEMORY -GDISTANCE=${d} --top-module ${bench} \
      -I$root -I$root/design/channels -I$root/design/generics \
      -I$root/design/pe -I$root/design/stage_controller -I$root/design/wrappers \
      $root/design/channels/neighbor_link_internal_v2.v \
      $root/design/generics/plane_status_reducer.sv \
      $root/design/generics/tree_compare_solver.sv \
      $root/design/generics/fifo_fwft.v \
      $root/design/channels/serdes.sv \
      $root/design/pe/processing_unit_single_FPGA_v2.v \
      $root/design/stage_controller/control_node_single_FPGA.v \
      $root/design/wrappers/single_FPGA_decoding_graph_dynamic_rsc.sv \
      $root/design/wrappers/Helios_single_FPGA_core.v \
      ${../helios + "/${bench}.sv"}
    mkdir -p "$out/bin" "$out/share"
    cp obj_dir/V${bench} "$out/bin/helios-finite-memory-sim"
    verilator --version > "$out/share/tool-version"
  ''
