# Verilator testbenches of single QShell RTL modules.
q:
let
  inherit (q)
    coyoteRoot
    coyoteSourceChecks
    lib
    pkgs
    ;

  abiSystemVerilogCheck =
    pkgs.runCommand "qshell-abi-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/abi/hdl/qshell_abi_generated.svh
            ../../hw/src/abi/hdl/qshell_record_first_beat.sv
            ../../hw/src/abi/hdl/qshell_record_parser.sv
            ../../hw/tests/qshell_golden_fixtures.svh
            ../../hw/tests/qshell_record_parser_tb.sv
          ];
        };
      }
      ''
        if grep -E '\$countones|function automatic int low_valid_bytes' \
             "$src/hw/src/abi/hdl/qshell_record_parser.sv"; then
          echo 'record parser regressed to wide keep-byte arithmetic' >&2
          exit 1
        fi
        verilator --binary --timing --top-module tb -Wno-fatal \
          -I"$src/hw/src/abi/hdl" -I"$src/hw/tests" \
          "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
          "$src/hw/src/abi/hdl/qshell_record_parser.sv" \
          "$src/hw/tests/qshell_record_parser_tb.sv"
        ./obj_dir/Vtb
        touch "$out"
      '';

  loopbackServiceSystemVerilogCheck =
    pkgs.runCommand "qshell-loopback-service-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/abi/hdl/qshell_abi_generated.svh
            ../../hw/src/app/service/hdl/qshell_loopback_service.sv
            ../../hw/tests/qshell_loopback_service_tb.sv
          ];
        };
      }
      ''
        verilator --binary --timing --assert --top-module tb -Wno-fatal \
          -I"$src/hw/src/abi/hdl" \
          -I"$src/hw/src/app/service/hdl" \
          "$src/hw/tests/qshell_loopback_service_tb.sv"
        ./obj_dir/Vtb
        touch "$out";
      '';

  qdmaWrWrapperSystemVerilogCheck = coyoteSourceChecks.qdmaWriteWrapperSimulation;

  routeDispatcherSystemVerilogCheck =
    pkgs.runCommand "qshell-route-dispatcher-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/abi/hdl/qshell_abi_generated.svh
            ../../hw/src/abi/hdl/qshell_record_first_beat.sv
            ../../hw/src/control/hdl/qshell_route_config.sv
            ../../hw/src/shell/hdl/qshell_correction_ownership.sv
            ../../hw/src/shell/hdl/qshell_event_counter_bank.sv
            ../../hw/src/shell/hdl/qshell_latency_statistics.sv
            ../../hw/src/shell/hdl/qshell_route_dispatcher.sv
            ../../hw/tests/qshell_route_dispatcher_tb.sv
            ../../hw/tests/qshell_route_dispatcher_model_top.sv
            ../../hw/tests/qshell_route_dispatcher_model_test.cpp
            ../../include/qshell/abi.hpp
            ../../include/qshell/qshell_abi_generated.hpp
            ../../include/qshell/reference_model.hpp
            ../../src/abi.cpp
            ../../src/reference_model.cpp
          ];
        };
      }
      ''
        route_dispatcher="$src/hw/src/shell/hdl/qshell_route_dispatcher.sv"
        grep -E '\(\*[[:space:]]*ram_style[[:space:]]*=[[:space:]]*"block"[[:space:]]*\*\)' \
          "$route_dispatcher" >/dev/null
        grep -F 'module qshell_route_record_memory' "$route_dispatcher" >/dev/null
        grep -F 'memory[write_address] <= write_data' "$route_dispatcher" >/dev/null
        grep -F 'read_data <= memory[read_address]' "$route_dispatcher" >/dev/null
        grep -F 'always_comb begin : record_memory_control' \
          "$route_dispatcher" >/dev/null
        grep -F 'state <= ST_ROUTE_SCAN;' "$route_dispatcher" >/dev/null
        grep -F 'ingress_route_scan_index <= ingress_route_scan_index + 1' \
          "$route_dispatcher" >/dev/null
        grep -F 'state <= ST_DECIDE;' "$route_dispatcher" >/dev/null
        grep -F 'state <= ST_REJECT;' "$route_dispatcher" >/dev/null
        grep -F 'config_phase <= CONFIG_LOOKUP;' "$route_dispatcher" >/dev/null
        grep -F 'config_phase <= CONFIG_EXECUTE;' "$route_dispatcher" >/dev/null
        if grep -F 'state == ST_VALIDATE ? captured_first_beat' \
          "$route_dispatcher" >/dev/null; then
          echo 'ingress state regressed into first-beat authorization data selection' >&2
          exit 1
        fi
        grep -F 'always_ff @(posedge aclk) begin : scan_correction_ownership' \
          "$route_dispatcher" >/dev/null
        if grep -F 'always_comb begin : correction_ownership_lookup' \
          "$route_dispatcher" >/dev/null; then
          echo 'correction ownership regressed to one-cycle parallel lookup' >&2
          exit 1
        fi
        if grep -F 'ownership_age' "$route_dispatcher" >/dev/null; then
          echo 'ownership retention regressed to parallel age updates' >&2
          exit 1
        fi
        grep -F 'ownership_valid[index][expire_slot]' \
          "$route_dispatcher" >/dev/null
        grep -F 'ownership_memory_write_data.expected_sequence <= ' \
          "$route_dispatcher" >/dev/null
        grep -F ') inst_ownership_memory (' "$route_dispatcher" >/dev/null
        grep -F '.DATA_W(OWNERSHIP_RECORD_W)' \
          "$route_dispatcher" >/dev/null
        if grep -E 'ownership_record_t ownership_memory[[:space:]]*$' \
          "$route_dispatcher" >/dev/null; then
          echo 'ownership metadata regressed to inferred struct-field LUTRAM' >&2
          exit 1
        fi
        grep -F 'OWNERSHIP_LOOKUP_WAIT' "$route_dispatcher" >/dev/null
        grep -F 'always_ff @(posedge aclk) begin : scan_release_context' \
          "$route_dispatcher" >/dev/null
        if grep -E 'logic \[31:0\] ownership_(capability|context|round|route_version)\[' \
          "$route_dispatcher"; then
          echo 'ownership metadata regressed to parallel register arrays' >&2
          exit 1
        fi
        if grep -F "ownership_expected_sequence[index][owner] <= '0" \
          "$route_dispatcher" >/dev/null; then
          echo 'ownership sequence payload regressed to parallel reset' >&2
          exit 1
        fi
        if grep -E 'logic[[:space:]]+\[[^]]+\][[:space:]]+beat_(data|keep|last)\[' \
          "$route_dispatcher" >/dev/null; then
          echo 'route records regressed to unpacked register-array storage' >&2
          exit 1
        fi

        verilator --binary --timing --top-module tb -Wno-fatal \
          -I"$src/hw/src/abi/hdl" \
          "$src/hw/src/control/hdl/qshell_route_config.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
          "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
          "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
          "$src/hw/tests/qshell_route_dispatcher_tb.sv"
        ./obj_dir/Vtb

        verilator --cc --exe --build --top-module qshell_route_dispatcher_model_top \
          -Wno-fatal --Mdir obj_model -CFLAGS "-std=c++17 -I$src/include" \
          -I"$src/hw/src/abi/hdl" \
          "$src/hw/src/control/hdl/qshell_route_config.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
          "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
          "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
          "$src/hw/tests/qshell_route_dispatcher_model_top.sv" \
          "$src/hw/tests/qshell_route_dispatcher_model_test.cpp" \
          "$src/src/abi.cpp" "$src/src/reference_model.cpp"
        ./obj_model/Vqshell_route_dispatcher_model_top
        touch "$out"
      '';

  recordSchedulerSystemVerilogCheck =
    pkgs.runCommand "qshell-record-scheduler-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/shell/hdl/qshell_latency_statistics.sv
            ../../hw/src/shell/hdl/qshell_record_scheduler.sv
            ../../hw/tests/qshell_latency_statistics_tb.sv
            ../../hw/tests/qshell_record_scheduler_tb.sv
            ../../hw/tests/qshell_record_scheduler_model_top.sv
            ../../hw/tests/qshell_record_scheduler_model_test.cpp
            ../../include/qshell/abi.hpp
            ../../include/qshell/qshell_abi_generated.hpp
            ../../include/qshell/reference_model.hpp
            ../../src/abi.cpp
            ../../src/reference_model.cpp
          ];
        };
      }
      ''
        scheduler="$src/hw/src/shell/hdl/qshell_record_scheduler.sv"
        grep -F 'route_latency_event_valid' "$scheduler" >/dev/null
        grep -F 'qshell_latency_statistics' "$scheduler" >/dev/null
        grep -F 'counter_backpressure_cycle <= telemetry_backpressure_cycle' \
          "$scheduler" >/dev/null
        grep -F 'counter_service_invalidation_delta <=' \
          "$scheduler" >/dev/null
        if grep -F 'task automatic record_queue_latency' "$scheduler" >/dev/null; then
          echo 'scheduler latency mutation regressed into the output path' >&2
          exit 1
        fi

        verilator --binary --timing --top-module tb -Wno-fatal \
          --Mdir obj_latency \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/tests/qshell_latency_statistics_tb.sv"
        ./obj_latency/Vtb

        verilator --binary --timing --top-module tb -Wno-fatal \
          --Mdir obj_scheduler \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$scheduler" \
          "$src/hw/tests/qshell_record_scheduler_tb.sv"
        ./obj_scheduler/Vtb

        verilator --cc --exe --build \
          --top-module qshell_record_scheduler_model_top \
          -Wno-fatal --Mdir obj_model -CFLAGS "-std=c++17 -I$src/include" \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$scheduler" \
          "$src/hw/tests/qshell_record_scheduler_model_top.sv" \
          "$src/hw/tests/qshell_record_scheduler_model_test.cpp" \
          "$src/src/abi.cpp" "$src/src/reference_model.cpp"
        ./obj_model/Vqshell_record_scheduler_model_top
        touch "$out"
      '';

  correctionSystemVerilogCheck =
    pkgs.runCommand "qshell-correction-validator-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/abi/hdl/qshell_abi_generated.svh
            ../../hw/src/abi/hdl/qshell_record_first_beat.sv
            ../../hw/src/control/hdl/qshell_route_config.sv
            ../../hw/src/shell/hdl/qshell_correction_ownership.sv
            ../../hw/src/shell/hdl/qshell_event_counter_bank.sv
            ../../hw/src/shell/hdl/qshell_latency_statistics.sv
            ../../hw/src/shell/hdl/qshell_route_dispatcher.sv
            ../../hw/src/shell/hdl/qshell_correction_router.sv
            ../../hw/tests/qshell_correction_validator_tb.sv
            ../../hw/tests/qshell_correction_model_top.sv
            ../../hw/tests/qshell_correction_model_test.cpp
            ../../include/qshell/abi.hpp
            ../../include/qshell/qshell_abi_generated.hpp
            ../../include/qshell/reference_model.hpp
            ../../src/abi.cpp
            ../../src/reference_model.cpp
          ];
        };
      }
      ''
        correction_router="$src/hw/src/shell/hdl/qshell_correction_router.sv"
        grep -E '\(\*[[:space:]]*ram_style[[:space:]]*=[[:space:]]*"block"[[:space:]]*\*\)' \
          "$correction_router" >/dev/null
        grep -F 'module qshell_correction_record_memory' \
          "$correction_router" >/dev/null
        grep -F 'memory[write_address] <= write_data' "$correction_router" >/dev/null
        grep -F 'read_data <= memory[read_address]' "$correction_router" >/dev/null
        grep -F 'always_comb begin : record_memory_control' \
          "$correction_router" >/dev/null
        grep -F 'assign parser_data = captured_first_beat' \
          "$correction_router" >/dev/null
        grep -F 'state <= ST_CHECK_FIRST;' "$correction_router" >/dev/null
        grep -F 'state <= ST_REJECT;' "$correction_router" >/dev/null
        if grep -E 'logic[[:space:]]+\[[^]]+\][[:space:]]+beat_(data|keep|last)\[' \
          "$correction_router" >/dev/null; then
          echo 'correction records regressed to unpacked register-array storage' >&2
          exit 1
        fi

        verilator --binary --timing --top-module tb -Wno-fatal \
          -I"$src/hw/src/abi/hdl" \
          "$src/hw/src/control/hdl/qshell_route_config.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
          "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
          "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
          "$src/hw/tests/qshell_correction_validator_tb.sv"
        ./obj_dir/Vtb

        verilator --cc --exe --build --top-module qshell_correction_model_top \
          -Wno-fatal --Mdir obj_model -CFLAGS "-std=c++17 -I$src/include" \
          -I"$src/hw/src/abi/hdl" \
          "$src/hw/src/control/hdl/qshell_route_config.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
          "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
          "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
          "$src/hw/tests/qshell_correction_model_top.sv" \
          "$src/hw/tests/qshell_correction_model_test.cpp" \
          "$src/src/abi.cpp" "$src/src/reference_model.cpp"
        ./obj_model/Vqshell_correction_model_top
        touch "$out"
      '';

  pauliFrameStoreSystemVerilogCheck =
    pkgs.runCommand "qshell-pauli-frame-store-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/shell/hdl/qshell_pauli_frame_store.sv
            ../../hw/tests/qshell_pauli_frame_store_tb.sv
          ];
        };
      }
      ''
        frame_store="$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv"
        grep -F 'pending_update_context_id <= update_context_id' \
          "$frame_store" >/dev/null
        grep -F 'update_phase == UPDATE_LOOKUP' "$frame_store" >/dev/null
        grep -F 'update_phase == UPDATE_CHECK_ENTRY' "$frame_store" >/dev/null
        grep -F 'update_phase == UPDATE_COMMIT_SELECT' "$frame_store" >/dev/null
        grep -F 'update_phase == UPDATE_COMMIT_WRITE' "$frame_store" >/dev/null
        grep -F 'mgmt_phase == MGMT_LOOKUP' "$frame_store" >/dev/null
        grep -F 'mgmt_phase == MGMT_EXECUTE' "$frame_store" >/dev/null
        grep -F 'mgmt_phase == MGMT_SCRUB' "$frame_store" >/dev/null
        grep -F "WORD_W'(frame_word) == mgmt_scrub_word" \
          "$frame_store" >/dev/null
        grep -F 'pending_mgmt_context_id <= mgmt_context_id' \
          "$frame_store" >/dev/null
        grep -F 'commit_entry_index <= commit_entry_index + 1' \
          "$frame_store" >/dev/null
        grep -F "WORD_W'(frame_word) == commit_command_word" \
          "$frame_store" >/dev/null
        grep -F 'selected_commit_x_mask = pending_update_x_masks' \
          "$frame_store" >/dev/null
        grep -F 'frame_x[frame_slot][frame_word] <= frame_x[frame_slot][frame_word] ^' \
          "$frame_store" >/dev/null
        if grep -E 'commit_word_[xz]_masks|checked_word_[xz]_masks' \
          "$frame_store" >/dev/null; then
          echo 'Pauli commit regressed to an expanded word-mask bank' >&2
          exit 1
        fi
        if grep -F 'frame_x[checked_update_slot]' "$frame_store" >/dev/null ||
           grep -F 'frame_z[checked_update_slot]' "$frame_store" >/dev/null; then
          echo 'Pauli frame validation regressed into the frame write cone' >&2
          exit 1
        fi
        for reset_payload in \
          "pending_update_word_indices <= '0" \
          "pending_update_x_masks <= '0" \
          "pending_update_z_masks <= '0" \
          "frame_x[slot][word] <= '0" \
          "frame_z[slot][word] <= '0"; do
          if grep -F "$reset_payload" "$frame_store" >/dev/null; then
            echo "Pauli payload regressed into reset/flush fanout: $reset_payload" >&2
            exit 1
          fi
        done

        verilator --binary --timing --top-module tb -Wno-fatal \
          "$frame_store" \
          "$src/hw/tests/qshell_pauli_frame_store_tb.sv"
        ./obj_dir/Vtb
        touch "$out"
      '';

  pauliFrameCommitSystemVerilogCheck =
    pkgs.runCommand "qshell-pauli-frame-commit-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/abi/hdl/qshell_abi_generated.svh
            ../../hw/src/control/hdl/qshell_frame_config.sv
            ../../hw/src/shell/hdl/qshell_pauli_frame_store.sv
            ../../hw/src/shell/hdl/qshell_residual_syndromes.sv
            ../../hw/src/shell/hdl/qshell_pauli_frame_commit.sv
            ../../hw/tests/qshell_pauli_frame_commit_tb.sv
          ];
        };
      }
      ''
        frame_commit="$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv"
        grep -F "default: frame_length = 88;" \
          "$frame_commit" >/dev/null
        if grep -F '20 * count' "$frame_commit" >/dev/null; then
          echo 'Pauli payload length decode regressed to a DSP multiplier' >&2
          exit 1
        fi

        verilator --binary --timing --top-module tb -Wno-fatal \
          -I"$src/hw/src/abi/hdl" \
          "$src/hw/src/control/hdl/qshell_frame_config.sv" \
          "$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv" \
          "$src/hw/src/shell/hdl/qshell_residual_syndromes.sv" \
          "$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
          "$src/hw/tests/qshell_pauli_frame_commit_tb.sv"
        ./obj_dir/Vtb
        touch "$out"
      '';

  slotBoundaryTraceSystemVerilogCheck =
    pkgs.runCommand "qshell-slot-boundary-trace-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/shell/hdl/qshell_slot_boundary_trace.sv
            ../../hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv
            ../../hw/tests/qshell_slot_boundary_trace_tb.sv
            ../../hw/tests/qshell_slot_boundary_trace_fifo_tb.sv
          ];
        };
      }
      ''
        verilator --binary --timing --top-module tb -Wno-fatal \
          "$src/hw/src/shell/hdl/qshell_slot_boundary_trace.sv" \
          "$src/hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv" \
          "$src/hw/tests/qshell_slot_boundary_trace_tb.sv"
        ./obj_dir/Vtb
        verilator --binary --timing --top-module tb -Wno-fatal --Mdir fifo_obj_dir \
          "$src/hw/src/shell/hdl/qshell_slot_boundary_trace.sv" \
          "$src/hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv" \
          "$src/hw/tests/qshell_slot_boundary_trace_fifo_tb.sv"
        ./fifo_obj_dir/Vtb
        touch "$out"
      '';

  serviceLifecycleSystemVerilogCheck =
    pkgs.runCommand "qshell-service-lifecycle-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/abi/hdl/qshell_abi_generated.svh
            ../../hw/src/control/hdl/qshell_route_config.sv
            ../../hw/src/control/hdl/qshell_frame_config.sv
            ../../hw/src/control/hdl/qshell_control_target.sv
            ../../hw/tests/qshell_control_test_pkg.sv
            ../../hw/tests/qshell_service_lifecycle_tb.sv
          ];
        };
      }
      ''
        verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
          -I${coyoteRoot}/hw/hdl/pkg \
          -I"$src/hw/src/abi/hdl" \
          "$src/hw/tests/qshell_control_test_pkg.sv" \
          ${coyoteRoot}/hw/hdl/pkg/axi_intf.sv \
          "$src/hw/src/control/hdl/qshell_route_config.sv" \
          "$src/hw/src/control/hdl/qshell_frame_config.sv" \
          "$src/hw/src/control/hdl/qshell_control_target.sv" \
          "$src/hw/tests/qshell_service_lifecycle_tb.sv"
        ./obj_dir/Vtb
        touch "$out"
      '';

  controlSystemVerilogCheck =
    pkgs.runCommand "qshell-control-systemverilog-check"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.stdenv.cc
          pkgs.verilator
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../hw/src/abi/hdl/qshell_abi_generated.svh
            ../../hw/src/abi/hdl/qshell_record_first_beat.sv
            ../../hw/src/control/hdl/qshell_route_config.sv
            ../../hw/src/control/hdl/qshell_frame_config.sv
            ../../hw/src/shell/hdl/qshell_correction_ownership.sv
            ../../hw/src/control/hdl/qshell_control_target.sv
            ../../hw/src/shell/hdl/qshell_event_counter_bank.sv
            ../../hw/src/shell/hdl/qshell_latency_statistics.sv
            ../../hw/src/shell/hdl/qshell_route_dispatcher.sv
            ../../hw/src/shell/hdl/qshell_record_scheduler.sv
            ../../hw/src/shell/hdl/qshell_round_router.sv
            ../../hw/src/shell/hdl/qshell_correction_router.sv
            ../../hw/src/shell/hdl/qshell_pauli_frame_store.sv
            ../../hw/src/shell/hdl/qshell_residual_syndromes.sv
            ../../hw/src/shell/hdl/qshell_pauli_frame_commit.sv
            ../../hw/src/shell/hdl/qshell_dynamic_service.sv
            ../../hw/src/shell/hdl/qshell_slot_link.sv
            ../../hw/src/shell/hdl/qshell_stream_skid_stage.sv
            ../../hw/src/shell/hdl/qshell_slot_boundary_trace.sv
            ../../hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv
            ../../hw/tests/qshell_control_test_pkg.sv
            ../../hw/tests/qshell_control_target_tb.sv
          ];
        };
      }
      ''
        control_target="$src/hw/src/control/hdl/qshell_control_target.sv"
        event_counters="$src/hw/src/shell/hdl/qshell_event_counter_bank.sv"
        scheduler="$src/hw/src/shell/hdl/qshell_record_scheduler.sv"
        dynamic_service="$src/hw/src/shell/hdl/qshell_dynamic_service.sv"
        dispatcher="$src/hw/src/shell/hdl/qshell_route_dispatcher.sv"
        correction="$src/hw/src/shell/hdl/qshell_correction_router.sv"
        first_beat="$src/hw/src/abi/hdl/qshell_record_first_beat.sv"
        grep -F '(* max_fanout = 128 *) logic datapath_snapshot_capture' \
          "$control_target" >/dev/null
        grep -F 'state <= STATE_DATAPATH_SNAPSHOT' \
          "$control_target" >/dev/null
        grep -F 'if (datapath_snapshot_capture)' "$control_target" >/dev/null
        if grep -F 'STATE_DATAPATH_SNAPSHOT && datapath_snapshot_capture' \
          "$control_target" >/dev/null; then
          echo 'snapshot capture regressed to a high-fanout combinational gate' >&2
          exit 1
        fi
        grep -F 'finish_datapath_snapshot();' "$control_target" >/dev/null
        grep -F 'module qshell_event_delta_memory' \
          "$event_counters" >/dev/null
        grep -F '(* ram_style = "block" *) logic [COUNTER_W-1:0] memory' \
          "$event_counters" >/dev/null
        grep -F 'snapshot_drain_count <= 2' \
          "$event_counters" >/dev/null
        grep -F 'snapshot_memory[snapshot_scan_index] <=' \
          "$event_counters" >/dev/null
        if grep -F 'for (genvar counter' "$event_counters" >/dev/null; then
          echo 'event counters regressed to one carry chain per code' >&2
          exit 1
        fi
        grep -F 'execution_command <= command_buffer' \
          "$control_target" >/dev/null
        grep -F 'state <= STATE_SERVICE_LOOKUP' "$control_target" >/dev/null
        grep -F 'state <= STATE_SERVICE_POLICY' "$control_target" >/dev/null
        grep -F 'state <= STATE_SERVICE_APPLY' "$control_target" >/dev/null
        service_apply="$(${pkgs.gawk}/bin/awk '
          /task automatic apply_service_update/ { capture = 1 }
          capture { print }
          capture && /endtask/ { exit }
        ' "$control_target")"
        if printf '%s\n' "$service_apply" | grep -F 'execution_command'; then
          echo 'service mutation regressed to the full command payload' >&2
          exit 1
        fi
        grep -F 'service_update_next_generation <=' \
          "$control_target" >/dev/null
        if printf '%s\n' "$service_apply" | \
             grep -F 'service_generation[slot] +'; then
          echo 'service mutation regressed to apply-cycle generation arithmetic' >&2
          exit 1
        fi
        grep -F 'response_buffer[response_build_word*64 +: 64]' \
          "$control_target" >/dev/null
        grep -F 'module qshell_snapshot_bank' "$dynamic_service" >/dev/null
        grep -F 'telemetry_snapshot_capture_local' "$dynamic_service" >/dev/null
        if grep -E 'logic \[65:0\]\[63:0\].*rejection' \
             "$dynamic_service" "$control_target"; then
          echo 'rejection telemetry regressed to a parallel 66x64 bus' >&2
          exit 1
        fi
        grep -F 'candidate_pending[service]' "$scheduler" >/dev/null
        grep -F '(* keep = "true", dont_touch = "true" *)' \
          "$scheduler" >/dev/null
        grep -F 'logic [SERVICE_SLOTS-1:0][ROUTE_INDEX_W-1:0] output_route;' \
          "$scheduler" >/dev/null
        grep -F 'logic [SERVICE_SLOTS-1:0][31:0] output_generation;' \
          "$scheduler" >/dev/null
        grep -F 'output_generation[service] == local_service_generation[service]' \
          "$scheduler" >/dev/null
        grep -F 'logic [ROUTE_SLOTS-1:0][63:0] route_latency_event_value;' \
          "$scheduler" >/dev/null
        if grep -F "route_latency_event_value <= '0" "$scheduler"; then
          echo 'scheduler event payload regressed to a wide reset cone' >&2
          exit 1
        fi
        grep -F 'register_memory_write_command' "$scheduler" >/dev/null
        grep -F 'if (scheduler_tready[service]) begin' \
          "$scheduler" >/dev/null
        if grep -F '!memory_read_data[output_route[service]]' \
             "$scheduler"; then
          echo 'scheduler BRAM output regressed into the next read command' >&2
          exit 1
        fi
        grep -F 'module qshell_scheduler_output_queue' "$scheduler" >/dev/null
        grep -F 'logic [DATA_W-1:0] data_slot0;' "$scheduler" >/dev/null
        grep -F "s_tready = 3'(count) + 3'(in_valid) <= 3'd2" "$scheduler" >/dev/null
        if grep -F 'count != 2 || drop' "$scheduler" >/dev/null; then
          echo 'scheduler invalidation logic feeds back into upstream ready' >&2
          exit 1
        fi
        grep -F 'logic [ROUTE_SLOTS-1:0][OCCUPANCY_W-1:0] occupancy;' \
          "$scheduler" >/dev/null
        grep -F 'buffered_record_complete[route]' "$scheduler" >/dev/null
        grep -F 'buffered_push_valid[service]' "$scheduler" >/dev/null
        if grep -F 'data_memory[2]' "$scheduler" >/dev/null ||
           grep -F '(m_tvalid && m_tready))' "$scheduler" >/dev/null; then
          echo 'scheduler output regressed to LUTRAM or downstream-ready feedthrough' >&2
          exit 1
        fi
        grep -F 'output_queue_idle[service]' "$scheduler" >/dev/null
        grep -F '.m_tvalid(m_tvalid[service])' "$scheduler" >/dev/null
        grep -F 'state == ST_ACCEPT' "$correction" >/dev/null
        if grep -F 'keep + 1' "$first_beat" "$dispatcher" "$correction"; then
          echo 'record keep validation regressed to a wide increment' >&2
          exit 1
        fi
        if grep -F '$countones' "$dispatcher" "$correction"; then
          echo 'record byte decoding regressed to a wide keep popcount' >&2
          exit 1
        fi
        if grep -F 'function automatic int low_valid_bytes' \
             "$dispatcher" "$correction"; then
          echo 'record byte decoding regressed to signed 32-bit arithmetic' >&2
          exit 1
        fi
        if grep -F 'for (int accept_route' "$dispatcher"; then
          echo 'ownership acceptance regressed to a full table decode' >&2
          exit 1
        fi
        grep -F 'route_commit_counter_event <= 1' "$dispatcher" >/dev/null
        grep -F 'if (route_commit_counter_event)' "$dispatcher" >/dev/null
        test "$(grep -Fc 'route_commits <= saturating_increment(route_commits)' \
          "$dispatcher")" -eq 1
        if grep -E "snapshot_(shell|ingress|correction|route|service|quiesce|threshold)[A-Za-z0-9_]* <= '0" \
          "$control_target" >/dev/null; then
          echo 'invalid snapshot payload regressed to wide reset fanout' >&2
          exit 1
        fi

        # A shell identity whose words differ, as a shell build defines it.
        verilator --binary --timing --top-module tb -Wno-fatal -Wno-MULTIDRIVEN \
          +define+QSHELL_SHELL_IDENTITY=f0e1d2c3b4a5968778695a4b3c2d1e0f00112233445566778899aabbccddeeff \
          -I${coyoteRoot}/hw/hdl/pkg \
          -I"$src/hw/src/abi/hdl" \
          "$src/hw/tests/qshell_control_test_pkg.sv" \
          ${coyoteRoot}/hw/hdl/pkg/axi_intf.sv \
          "$src/hw/src/control/hdl/qshell_route_config.sv" \
          "$src/hw/src/control/hdl/qshell_frame_config.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_ownership.sv" \
          "$src/hw/src/abi/hdl/qshell_record_first_beat.sv" \
          "$src/hw/src/control/hdl/qshell_control_target.sv" \
          "$src/hw/src/shell/hdl/qshell_event_counter_bank.sv" \
          "$src/hw/src/shell/hdl/qshell_latency_statistics.sv" \
          "$src/hw/src/shell/hdl/qshell_route_dispatcher.sv" \
          "$src/hw/src/shell/hdl/qshell_record_scheduler.sv" \
          "$src/hw/src/shell/hdl/qshell_round_router.sv" \
          "$src/hw/src/shell/hdl/qshell_correction_router.sv" \
          "$src/hw/src/shell/hdl/qshell_pauli_frame_store.sv" \
          "$src/hw/src/shell/hdl/qshell_residual_syndromes.sv" \
          "$src/hw/src/shell/hdl/qshell_pauli_frame_commit.sv" \
          "$src/hw/src/shell/hdl/qshell_slot_boundary_trace.sv" \
          "$src/hw/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv" \
          "$src/hw/src/shell/hdl/qshell_slot_link.sv" \
          "$src/hw/src/shell/hdl/qshell_stream_skid_stage.sv" \
          "$src/hw/src/shell/hdl/qshell_dynamic_service.sv" \
          "$src/hw/tests/qshell_control_target_tb.sv"
        ./obj_dir/Vtb
        touch "$out"
      '';
in
{
  inherit
    abiSystemVerilogCheck
    loopbackServiceSystemVerilogCheck
    qdmaWrWrapperSystemVerilogCheck
    routeDispatcherSystemVerilogCheck
    recordSchedulerSystemVerilogCheck
    correctionSystemVerilogCheck
    pauliFrameStoreSystemVerilogCheck
    pauliFrameCommitSystemVerilogCheck
    slotBoundaryTraceSystemVerilogCheck
    serviceLifecycleSystemVerilogCheck
    controlSystemVerilogCheck
    ;
}
