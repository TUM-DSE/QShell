# CMake configuration of the hardware sources.
q:
let
  inherit (q)
    coyoteRoot
    lib
    pkgs
    qshellShellHwSource
    qshellShells
    qshellV80CoprocessorStaticHwSource
    qshellV80RegionShell
    ;

  qshellFakeXilinxTools = pkgs.runCommand "qshell-fake-xilinx-tools" { } ''
    mkdir -p "$out/bin"
    for tool in vivado xsc vitis_hls; do
      cat > "$out/bin/$tool" <<'EOF'
    #!${pkgs.runtimeShell}
    exit 0
    EOF
      chmod +x "$out/bin/$tool"
    done
  '';

  buildConfigurationCheck =
    pkgs.runCommand "qshell-build-configuration-check"
      {
        nativeBuildInputs = [
          pkgs.cmake
          pkgs.ninja
          pkgs.stdenv.cc
          (pkgs.python3.withPackages (ps: [ ps.jinja2 ]))
        ];
      }
      ''
        python3 ${../../hw/tests/build_configuration_test.py} \
          ${qshellShellHwSource} ${coyoteRoot} "$out"
      '';

  coprocessorStaticSourceRenderCheck =
    pkgs.runCommand "qshell-v80-coprocessor-static-source-render"
      {
        COYOTE_ROOT = coyoteRoot;
        nativeBuildInputs = [
          pkgs.cmake
          pkgs.gnumake
          pkgs.stdenv.cc
          (pkgs.python3.withPackages (ps: [ ps.jinja2 ]))
          qshellFakeXilinxTools
        ];
      }
      ''
        set -euo pipefail
        static_source=${qshellV80CoprocessorStaticHwSource}
        test -f "$static_source/CMakeLists.txt"
        test -f "$static_source/static-fixture/vfpga_top.svh"
        test ! -e "$static_source/floorplans"
        test ! -e "$static_source/src"

        cmake -S "$static_source" -B "$TMPDIR/static" \
          -DCYT_DIR:PATH=${coyoteRoot} \
          -DFDEV_NAME:STRING=v80 \
          -DBUILD_APP:STRING=0 \
          -DBUILD_STATIC:STRING=1 \
          -DBUILD_SHELL:STRING=0 \
          -DEN_PR:STRING=0 \
          -DEN_SHELL_PBLOCK:STRING=1 \
          -DSCLK_F:STRING=333 \
          -DEN_V80_R5_PLATFORM:STRING=1 \
          -DEN_V80_R5_PROVIDER:STRING=1 \
          -DPCIE_GEN:STRING=5 \
          -DQSHELL_STATIC_ONLY_BUILD:BOOL=ON
        cmake --build "$TMPDIR/static" --target help \
          > "$TMPDIR/static-targets.txt"
        grep -F 'project' "$TMPDIR/static-targets.txt" >/dev/null
        grep -F 'synth' "$TMPDIR/static-targets.txt" >/dev/null
        grep -F 'QSHELL_STATIC_ONLY_BUILD:BOOL=ON' \
          "$TMPDIR/static/CMakeCache.txt" >/dev/null
        grep -F 'EN_SHELL_PBLOCK:STRING=1' \
          "$TMPDIR/static/CMakeCache.txt" >/dev/null
        grep -E '^set cfg\(en_shell_pblock\)[[:space:]]+1$' \
          "$TMPDIR/static/base.tcl" >/dev/null
        grep -F '$hw_dir/constraints/$cfg(fdev)/fplan' \
          "$TMPDIR/static/link.tcl" >/dev/null

        if cmake -S "$static_source" -B "$TMPDIR/invalid" \
          -DCYT_DIR:PATH=${coyoteRoot} \
          -DFDEV_NAME:STRING=v80 \
          -DBUILD_STATIC:STRING=0 \
          -DQSHELL_STATIC_ONLY_BUILD:BOOL=ON; then
          echo 'static-only source accepted BUILD_STATIC=0' >&2
          exit 1
        fi
        touch "$out"
      '';

  # Multi-region shells forward application host streams by default;
  # an explicit OFF must reach Coyote, and one region keeps the credits.
  hostForwardConfigurationCheck =
    let
      configure =
        name: shell: extraFlags:
        let
          flags = shell.coyoteTwoStage.shellCmakeFlags ++ extraFlags;
        in
        ''
          cmake -S ${qshellShellHwSource} -B "$TMPDIR/${name}" \
            -DCYT_DIR:PATH=${coyoteRoot} \
            ${lib.escapeShellArgs flags} >/dev/null
        '';
      expect = name: value: ''
        grep -E '^set cfg\(en_user_host_forward\)[[:space:]]+${value}$' \
          "$TMPDIR/${name}/base.tcl" >/dev/null || {
          echo "${name}: expected en_user_host_forward ${value}" >&2
          exit 1
        }
      '';
    in
    pkgs.runCommand "qshell-host-forward-configuration"
      {
        COYOTE_ROOT = coyoteRoot;
        nativeBuildInputs = [
          pkgs.cmake
          pkgs.gnumake
          pkgs.stdenv.cc
          (pkgs.python3.withPackages (ps: [ ps.jinja2 ]))
          qshellFakeXilinxTools
        ];
      }
      ''
        set -euo pipefail
        ${configure "regions" qshellV80RegionShell [ ]}
        ${expect "regions" "1"}
        ${configure "regions-off" qshellV80RegionShell [ "-DEN_USER_HOST_FORWARD:BOOL=OFF" ]}
        ${expect "regions-off" "0"}
        ${configure "single" qshellShells.v80 [ ]}
        ${expect "single" "0"}
        touch "$out"
      '';
in
{
  inherit
    qshellFakeXilinxTools
    buildConfigurationCheck
    coprocessorStaticSourceRenderCheck
    hostForwardConfigurationCheck
    ;
}
