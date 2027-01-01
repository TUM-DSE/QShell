# CMake configuration of the hardware sources against the pinned Coyote: the
# build-configuration test, host-stream forwarding defaults and the R5
# co-processor static-only source.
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

  # Configuration needs the Xilinx tools on PATH but never runs them.
  fakeXilinxTools = pkgs.symlinkJoin {
    name = "qshell-fake-xilinx-tools";
    paths = map (tool: pkgs.writeShellScriptBin tool "exit 0") [
      "vivado"
      "xsc"
      "vitis_hls"
    ];
  };
  configureInputs = [
    pkgs.cmake
    pkgs.gnumake
    pkgs.stdenv.cc
    (pkgs.python3.withPackages (ps: [ ps.jinja2 ]))
    fakeXilinxTools
  ];

  # One check of expectations [ source setting value cmake-flags... ]
  # (expect-base-tcl.sh).
  mkBaseTclCheck =
    name: expectations:
    let
      expect = expectation: "bash ${./expect-base-tcl.sh} ${lib.escapeShellArgs expectation}\n";
    in
    pkgs.runCommand name {
      COYOTE_ROOT = coyoteRoot;
      nativeBuildInputs = configureInputs;
    } (lib.concatMapStrings expect expectations + "touch $out\n");

  shellFlags = shell: shell.coyoteTwoStage.shellCmakeFlags;
  staticSource = qshellV80CoprocessorStaticHwSource;
in
{
  build-configuration =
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

  # Multi-region shells forward application host streams by default;
  # an explicit OFF must reach Coyote, and one region keeps the credits.
  qshell-host-forward-configuration = mkBaseTclCheck "qshell-host-forward-configuration" [
    (
      [
        qshellShellHwSource
        "en_user_host_forward"
        "1"
      ]
      ++ shellFlags qshellV80RegionShell
    )
    (
      [
        qshellShellHwSource
        "en_user_host_forward"
        "0"
      ]
      ++ shellFlags qshellV80RegionShell
      ++ [ "-DEN_USER_HOST_FORWARD:BOOL=OFF" ]
    )
    (
      [
        qshellShellHwSource
        "en_user_host_forward"
        "0"
      ]
      ++ shellFlags qshellShells.v80
    )
  ];

  # The static-only source configures with its shell pblock and refuses a
  # build without the static layer.
  qshell-coprocessor-static-source-render =
    let
      flags = [
        "-DFDEV_NAME:STRING=v80"
        "-DBUILD_APP:STRING=0"
        "-DBUILD_SHELL:STRING=0"
        "-DEN_PR:STRING=0"
        "-DEN_SHELL_PBLOCK:STRING=1"
        "-DSCLK_F:STRING=333"
        "-DEN_V80_R5_PLATFORM:STRING=1"
        "-DEN_V80_R5_PROVIDER:STRING=1"
        "-DPCIE_GEN:STRING=5"
        "-DQSHELL_STATIC_ONLY_BUILD:BOOL=ON"
      ];
    in
    mkBaseTclCheck "qshell-v80-coprocessor-static-source-render" [
      (
        [
          staticSource
          "en_shell_pblock"
          "1"
          "-DBUILD_STATIC:STRING=1"
        ]
        ++ flags
      )
      (
        [
          staticSource
          "en_shell_pblock"
          "refused"
          "-DBUILD_STATIC:STRING=0"
        ]
        ++ flags
      )
    ];
}
