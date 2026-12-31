# Out-of-context synthesis and placement analyses of single QShell modules.
q:
let
  inherit (q)
    coyoteNix
    doctor
    lib
    pkgs
    qshellBoards
    tools
    xilinxShareRoot
    ;

  qshellModuleSynthesisPolicy = {
    rejectSetupWnsBelow = 0.0;
    passSetupWnsAtLeast = 0.5;
    maximumLogicLevels = null;
    maxPaths = 100;
    maxFanoutNets = 100;
  };

  mkQshellModuleTimingSource =
    fileset:
    lib.fileset.toSource {
      root = ../hw;
      fileset = lib.fileset.unions (
        [
          ../hw/timing/analyze_module.tcl
          ../hw/timing/place_module.tcl
          ../hw/timing/synthesis_analysis_helpers.tcl
        ]
        ++ fileset
      );
    };

  qshellModuleTimingDefinitions = {
    correction-router = {
      top = "qshell_correction_router_timing_top";
      source = mkQshellModuleTimingSource [
        ../hw/src/abi/hdl/qshell_abi_generated.svh
        ../hw/src/abi/hdl/qshell_record_first_beat.sv
        ../hw/src/shell/hdl/qshell_correction_ownership.sv
        ../hw/src/shell/hdl/qshell_event_counter_bank.sv
        ../hw/src/shell/hdl/qshell_latency_statistics.sv
        ../hw/src/shell/hdl/qshell_correction_router.sv
        ../hw/timing/qshell_correction_router_timing_top.sv
      ];
      manifest = [
        "src/shell/hdl/qshell_correction_ownership.sv"
        "src/abi/hdl/qshell_record_first_beat.sv"
        "src/shell/hdl/qshell_event_counter_bank.sv"
        "src/shell/hdl/qshell_latency_statistics.sv"
        "src/shell/hdl/qshell_correction_router.sv"
        "timing/qshell_correction_router_timing_top.sv"
      ];
    };
    latency-statistics = {
      top = "qshell_latency_statistics_timing_top";
      source = mkQshellModuleTimingSource [
        ../hw/src/shell/hdl/qshell_latency_statistics.sv
        ../hw/timing/qshell_latency_statistics_timing_top.sv
      ];
      manifest = [
        "src/shell/hdl/qshell_latency_statistics.sv"
        "timing/qshell_latency_statistics_timing_top.sv"
      ];
    };
    route-dispatcher = {
      top = "qshell_route_dispatcher_timing_top";
      source = mkQshellModuleTimingSource [
        ../hw/src/abi/hdl/qshell_abi_generated.svh
        ../hw/src/abi/hdl/qshell_record_first_beat.sv
        ../hw/src/control/hdl/qshell_route_config.sv
        ../hw/src/shell/hdl/qshell_correction_ownership.sv
        ../hw/src/shell/hdl/qshell_event_counter_bank.sv
        ../hw/src/shell/hdl/qshell_latency_statistics.sv
        ../hw/src/shell/hdl/qshell_route_dispatcher.sv
        ../hw/timing/qshell_route_dispatcher_timing_top.sv
      ];
      manifest = [
        "src/control/hdl/qshell_route_config.sv"
        "src/shell/hdl/qshell_correction_ownership.sv"
        "src/abi/hdl/qshell_record_first_beat.sv"
        "src/shell/hdl/qshell_event_counter_bank.sv"
        "src/shell/hdl/qshell_latency_statistics.sv"
        "src/shell/hdl/qshell_route_dispatcher.sv"
        "timing/qshell_route_dispatcher_timing_top.sv"
      ];
    };
    record-scheduler = {
      top = "qshell_record_scheduler";
      source = mkQshellModuleTimingSource [
        ../hw/src/shell/hdl/qshell_latency_statistics.sv
        ../hw/src/shell/hdl/qshell_record_scheduler.sv
      ];
      manifest = [
        "src/shell/hdl/qshell_latency_statistics.sv"
        "src/shell/hdl/qshell_record_scheduler.sv"
      ];
    };
  };

  # Area of residual-syndrome forwarding: the frame commit with its
  # residual store and two slot-input stages, against the same boundary
  # built without forwarding.
  qshellResidualForwardingAreaDefinitions =
    lib.genAttrs [ "residual-forwarding" "residual-forwarding-baseline" ]
      (name: {
        top =
          if name == "residual-forwarding" then
            "qshell_residual_forwarding_timing_top"
          else
            "qshell_residual_forwarding_baseline_timing_top";
        source = mkQshellModuleTimingSource [
          ../hw/src/abi/hdl/qshell_abi_generated.svh
          ../hw/src/control/hdl/qshell_frame_config.sv
          ../hw/src/shell/hdl/qshell_pauli_frame_store.sv
          ../hw/src/shell/hdl/qshell_residual_syndromes.sv
          ../hw/src/shell/hdl/qshell_pauli_frame_commit.sv
          ../hw/timing/qshell_residual_forwarding_timing_top.sv
        ];
        manifest = [
          "src/control/hdl/qshell_frame_config.sv"
          "src/shell/hdl/qshell_pauli_frame_store.sv"
          "src/shell/hdl/qshell_residual_syndromes.sv"
          "src/shell/hdl/qshell_pauli_frame_commit.sv"
          "timing/qshell_residual_forwarding_timing_top.sv"
        ];
      });

  qshellModuleTimingPlatforms = {
    v80 = {
      board = "v80";
      architecture = "versal";
      part = "xcv80-lsva4737-2MHP-e-S";
      clockPeriodNs = 3.003;
      xilinxVersion = qshellBoards.v80.xilinxVersion;
    };
    u280 = {
      board = "u280";
      architecture = "ultrascale_plus";
      part = "xcu280-fsvh2892-2L-e";
      clockPeriodNs = 4.000;
      xilinxVersion = qshellBoards.u280.xilinxVersion;
    };
  };

  mkQshellModuleTimingPackageFor =
    platform: moduleName: definition:
    let
      inherit (definition) top source manifest;
      policy = definition.policy or qshellModuleSynthesisPolicy;
      rawManifest = pkgs.writeText "qshell-${moduleName}-sources.txt" (
        lib.concatStringsSep "\n" manifest + "\n"
      );
      maximumLogicLevelsArg =
        if policy.maximumLogicLevels == null then "null" else toString policy.maximumLogicLevels;
      raw = pkgs.stdenvNoCC.mkDerivation {
        pname = "qshell-${platform.board}-${moduleName}-synthesis-analysis-raw";
        version = "0.1.0";
        src = source;
        dontUnpack = true;
        dontConfigure = true;
        dontFixup = true;
        nativeBuildInputs = [
          doctor.xilinxShell
          pkgs.jq
          tools.vivado
        ];
        COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
        COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
        COYOTE_NIX_XILINX_VERSION = platform.xilinxVersion;
        COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
        __impureHostDeps = [ (toString xilinxShareRoot) ];
        buildPhase = ''
          runHook preBuild
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME" module-analysis
          vivado -mode batch \
            -source "$src/timing/analyze_module.tcl" \
            -tclargs \
              "$src" \
              ${rawManifest} \
              '${top}' \
              '${platform.part}' \
              '${toString platform.clockPeriodNs}' \
              "$PWD/module-analysis" \
              '${toString policy.maxPaths}' \
              '${toString policy.maxFanoutNets}'
          runHook postBuild
        '';
        installPhase = ''
          runHook preInstall
          mkdir -p "$out" "$out/metadata" "$out/logs"
          cp -R module-analysis/checkpoints module-analysis/reports "$out/"
          if [ -f vivado.log ]; then
            install -m0644 vivado.log "$out/logs/vivado.log"
          fi
          if [ -f vivado.jou ]; then
            install -m0644 vivado.jou "$out/logs/vivado.jou"
          fi
          install -m0644 ${rawManifest} "$out/metadata/sources.txt"
          jq --arg source '${toString source}' \
             --arg module '${moduleName}' \
            '. + {provenance: {hardwareSource: $source, module: $module}}' \
            "$out/reports/summary.json" \
            > "$out/metadata/raw-analysis.json"
          runHook postInstall
        '';
        passthru.qshellModuleSynthesisAnalysis = {
          schemaVersion = 1;
          scope = "module-out-of-context";
          board = platform.board;
          inherit
            moduleName
            top
            source
            policy
            ;
          rawMetadata = "metadata/raw-analysis.json";
        };
        meta = {
          description = "QShell ${platform.board} ${moduleName} out-of-context synthesis analysis";
          platforms = [ "x86_64-linux" ];
        };
      };
      packageMetadata = pkgs.writeText "qshell-${moduleName}-synthesis-package.json" (
        builtins.toJSON {
          schemaVersion = 1;
          api = "qshell.module-synthesis-analysis/v1";
          kind = "qshell-module-synthesis-assessment-package";
          predictiveOnly = true;
          board = platform.board;
          fpgaArchitecture = platform.architecture;
          fpgaPart = platform.part;
          targetClockPeriodNs = platform.clockPeriodNs;
          inherit moduleName top policy;
          provenance.hardwareSource = toString source;
        }
      );
      analysis =
        pkgs.runCommand "qshell-${platform.board}-${moduleName}-synthesis-analysis"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.jq
            ];
            passthru.qshellModuleSynthesisAnalysis = {
              schemaVersion = 1;
              api = "qshell.module-synthesis-analysis/v1";
              board = platform.board;
              inherit
                moduleName
                top
                source
                policy
                raw
                ;
              metadata = "metadata/synthesis-analysis.json";
              classification = "metadata/classification";
            };
          }
          ''
            mkdir -p "$out/metadata"
            ln -s ${raw}/checkpoints "$out/checkpoints"
            ln -s ${raw}/reports "$out/reports"
            if [ -d ${raw}/logs ]; then
              ln -s ${raw}/logs "$out/logs"
            fi
            bash ${coyoteNix.outPath}/nix/tools/assess-synthesis-analysis-result.sh \
              ${raw}/metadata/raw-analysis.json \
              "$TMPDIR/assessment.json" \
              '${toString policy.rejectSetupWnsBelow}' \
              '${toString policy.passSetupWnsAtLeast}' \
              '${maximumLogicLevelsArg}'
            jq -s '.[0] + { package: .[1] }' \
              "$TMPDIR/assessment.json" \
              ${packageMetadata} \
              > "$out/metadata/synthesis-analysis.json"
            bash ${coyoteNix.outPath}/nix/tools/check-synthesis-assessment-result.sh \
              --validate-only "$out/metadata/synthesis-analysis.json"
            jq -r '.classification' "$out/metadata/synthesis-analysis.json" \
              > "$out/metadata/classification"
          '';
      gate =
        pkgs.runCommand "qshell-${platform.board}-${moduleName}-synthesis-analysis-gate"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.jq
            ];
          }
          ''
            assessment=${analysis}/metadata/synthesis-analysis.json
            COYOTE_SYNTHESIS_ANALYSIS_PATH=${analysis} \
              bash ${coyoteNix.outPath}/nix/tools/check-synthesis-assessment-result.sh \
                "$assessment"
            mkdir -p "$out/metadata"
            cp "$assessment" "$out/metadata/synthesis-analysis.json"
            cp ${analysis}/metadata/classification \
              "$out/metadata/classification"
          '';
      placement = pkgs.stdenvNoCC.mkDerivation {
        pname = "qshell-${platform.board}-${moduleName}-placement-analysis";
        version = "0.1.0";
        dontUnpack = true;
        dontConfigure = true;
        dontFixup = true;
        nativeBuildInputs = [
          doctor.xilinxShell
          tools.vivado
        ];
        COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
        COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
        COYOTE_NIX_XILINX_VERSION = platform.xilinxVersion;
        COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
        __impureHostDeps = [ (toString xilinxShareRoot) ];
        buildPhase = ''
          runHook preBuild
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME" module-placement
          vivado -mode batch \
            -source "${source}/timing/place_module.tcl" \
            -tclargs \
              "${raw}/checkpoints/${top}.dcp" \
              "$PWD/module-placement" \
              '${toString policy.maxPaths}' \
              '${toString policy.maxFanoutNets}'
          runHook postBuild
        '';
        installPhase = ''
          runHook preInstall
          mkdir -p "$out" "$out/logs"
          cp -R module-placement/checkpoints module-placement/reports "$out/"
          if [ -f vivado.log ]; then
            install -m0644 vivado.log "$out/logs/vivado.log"
          fi
          if [ -f vivado.jou ]; then
            install -m0644 vivado.jou "$out/logs/vivado.jou"
          fi
          runHook postInstall
        '';
        passthru.qshellModulePlacementAnalysis = {
          schemaVersion = 1;
          scope = "module-out-of-context-placement";
          board = platform.board;
          inherit
            moduleName
            top
            source
            raw
            policy
            ;
          metadata = "reports/summary.json";
        };
        meta = {
          description = "QShell ${platform.board} ${moduleName} out-of-context placement analysis";
          platforms = [ "x86_64-linux" ];
        };
      };
    in
    {
      inherit
        raw
        analysis
        gate
        placement
        source
        policy
        top
        ;
      module = moduleName;
    };

  mkQshellModuleTimingPackage = mkQshellModuleTimingPackageFor qshellModuleTimingPlatforms.v80;

  qshellModuleTimingPackages =
    let
      mkV80 = mkQshellModuleTimingPackage;
    in
    lib.mapAttrs mkV80 qshellModuleTimingDefinitions;

  qshellU280ModuleTimingPackages =
    let
      mkU280 = mkQshellModuleTimingPackageFor qshellModuleTimingPlatforms.u280;
    in
    lib.mapAttrs mkU280 qshellModuleTimingDefinitions;

  qshellModuleTimingRetunedLatency = mkQshellModuleTimingPackage "latency-statistics" (
    qshellModuleTimingDefinitions.latency-statistics
    // {
      policy = qshellModuleSynthesisPolicy // {
        rejectSetupWnsBelow = -0.25;
        passSetupWnsAtLeast = 0.75;
      };
    }
  );

  qshellMutatedCorrectionTimingSource =
    pkgs.runCommand "qshell-correction-router-representative-source-mutation" { }
      ''
        cp -R ${qshellModuleTimingDefinitions.correction-router.source} "$out"
        chmod u+w "$out/src/shell/hdl/qshell_correction_router.sv"
        printf '\n// Representative focused timing-cache mutation.\n' \
          >> "$out/src/shell/hdl/qshell_correction_router.sv"
      '';

  qshellModuleTimingMutatedCorrection = mkQshellModuleTimingPackage "correction-router" (
    qshellModuleTimingDefinitions.correction-router
    // {
      source = qshellMutatedCorrectionTimingSource;
    }
  );

  recordSchedulerSynthesisCheck =
    pkgs.runCommand "qshell-record-scheduler-synthesis-check"
      {
        nativeBuildInputs = [
          doctor.xilinxShell
          tools.vivado
        ];
        COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
        COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
        COYOTE_NIX_XILINX_VERSION = qshellBoards.u280.xilinxVersion;
        COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
        __impureHostDeps = [ (toString xilinxShareRoot) ];
        src = lib.fileset.toSource {
          root = ../.;
          fileset = lib.fileset.unions [
            ../hw/src/shell/hdl/qshell_latency_statistics.sv
            ../hw/src/shell/hdl/qshell_record_scheduler.sv
          ];
        };
      }
      ''
        mkdir -p "$out" "$TMPDIR/home"
        export HOME="$TMPDIR/home"
        cat > synth.tcl <<'EOF'
        create_project -in_memory -part xcu280-fsvh2892-2L-e
        read_verilog -sv $::env(src)/hw/src/shell/hdl/qshell_latency_statistics.sv
        read_verilog -sv $::env(src)/hw/src/shell/hdl/qshell_record_scheduler.sv
        synth_design -top qshell_record_scheduler \
          -part xcu280-fsvh2892-2L-e -mode out_of_context
        create_clock -name aclk -period 4.000 [get_ports aclk]
        set_false_path -from [get_ports aresetn]
        set brams [get_cells -hier -filter {REF_NAME =~ RAMB*}]
        set flops [get_cells -hier -filter {REF_NAME =~ FD*}]
        set luts [get_cells -hier -filter {REF_NAME =~ LUT*}]
        puts "QSHELL_SCHEDULER_SYNTHESIS brams=[llength $brams] flops=[llength $flops] luts=[llength $luts]"
        if {[llength $brams] < 32 || [llength $brams] > 80} {
          error "scheduler block RAM count is outside the physical envelope"
        }
        if {[llength $flops] > 10000} {
          error "scheduler synthesized to too many flip-flops"
        }
        if {[llength $luts] > 20000} {
          error "scheduler synthesized to too many LUTs"
        }
        set setup_path [get_timing_paths -delay_type max -max_paths 1]
        set setup_wns [get_property SLACK $setup_path]
        puts "QSHELL_SCHEDULER_TIMING setup_wns_ns=$setup_wns target_period_ns=4.000"
        report_timing_summary -file $::env(out)/timing_summary.rpt
        report_timing -delay_type max -max_paths 100 \
          -file $::env(out)/setup_paths.rpt
        report_utilization -file $::env(out)/utilization.rpt
        write_checkpoint -force $::env(out)/scheduler_synthesized.dcp
        EOF
        vivado -mode batch -source synth.tcl 2>&1 | tee "$out/vivado.log"
        grep -E 'QSHELL_SCHEDULER_(SYNTHESIS|TIMING)' \
          "$out/vivado.log" > "$out/summary.txt"
      '';

  recordSchedulerPlacementCheck = pkgs.stdenvNoCC.mkDerivation {
    pname = "qshell-u280-record-scheduler-placement-analysis";
    version = "0.1.0";
    dontUnpack = true;
    dontConfigure = true;
    dontFixup = true;
    nativeBuildInputs = [
      doctor.xilinxShell
      tools.vivado
    ];
    COYOTE_NIX_XILINX_SHELL = "${doctor.xilinxShell}/bin/xilinx-shell";
    COYOTE_NIX_XILINX_SHARE_ROOT = toString xilinxShareRoot;
    COYOTE_NIX_XILINX_VERSION = qshellBoards.u280.xilinxVersion;
    COYOTE_NIX_NCURSES6_LIB = "${pkgs.ncurses6}/lib/libtinfo.so.6";
    __impureHostDeps = [ (toString xilinxShareRoot) ];
    buildPhase = ''
      runHook preBuild
      export HOME="$TMPDIR/home"
      mkdir -p "$HOME" module-placement
      vivado -mode batch \
        -source "${qshellModuleTimingDefinitions.record-scheduler.source}/timing/place_module.tcl" \
        -tclargs \
          ${recordSchedulerSynthesisCheck}/scheduler_synthesized.dcp \
          "$PWD/module-placement" 100 100
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out" "$out/logs"
      cp -R module-placement/checkpoints module-placement/reports "$out/"
      if [ -f vivado.log ]; then
        install -m0644 vivado.log "$out/logs/vivado.log"
      fi
      if [ -f vivado.jou ]; then
        install -m0644 vivado.jou "$out/logs/vivado.jou"
      fi
      runHook postInstall
    '';
    meta = {
      description = "QShell U280 scheduler out-of-context placement analysis";
      platforms = [ "x86_64-linux" ];
    };
  };
in
{
  inherit
    qshellModuleSynthesisPolicy
    mkQshellModuleTimingSource
    qshellModuleTimingDefinitions
    qshellResidualForwardingAreaDefinitions
    qshellModuleTimingPlatforms
    mkQshellModuleTimingPackageFor
    mkQshellModuleTimingPackage
    qshellModuleTimingPackages
    qshellU280ModuleTimingPackages
    qshellModuleTimingRetunedLatency
    qshellMutatedCorrectionTimingSource
    qshellModuleTimingMutatedCorrection
    recordSchedulerSynthesisCheck
    recordSchedulerPlacementCheck
    ;
}
