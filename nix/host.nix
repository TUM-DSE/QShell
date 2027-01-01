# Host programs: the QShell CLI/library, the portable evaluator and the ABI tools.
q:
let
  inherit (q)
    coyoteRoot
    lib
    pkgs
    qshellEvaluationSource
    qshellHostSource
    treefmtEval
    ;

  qshellEvaluation = pkgs.stdenv.mkDerivation {
    pname = "qshell-evaluator";
    version = "0.1.0";
    src = qshellEvaluationSource;

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
    ];
    buildInputs = [ pkgs.nlohmann_json ];

    cmakeFlags = [
      "-GNinja"
      "-DQSHELL_EVALUATION_ONLY=ON"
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
      description = "Portable QShell trace-driven evaluator";
      mainProgram = "qshell-evaluate";
      platforms = lib.platforms.unix;
    };
  };

  rpath = "$out/lib:${
    lib.makeLibraryPath [
      pkgs.boost
      pkgs.stdenv.cc.cc
    ]
  }";

  qshellHost = pkgs.stdenv.mkDerivation {
    pname = "qshell-host";
    version = "0.1.0";
    src = qshellHostSource;

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
      pkgs.pkg-config
      pkgs.patchelf
      pkgs.makeWrapper
    ];
    buildInputs = [
      pkgs.boost
      pkgs.nlohmann_json
    ];

    COYOTE_ROOT = coyoteRoot;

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

    postInstall = ''
      bash ${./scripts/install-qshell-host.sh} $out ${rpath}
      for program in qshell qshelld qshell-evaluate; do
        makeWrapper $out/libexec/$program $out/bin/$program --prefix LD_LIBRARY_PATH : $out/lib
      done
    '';

    meta = {
      description = "QShell host-side control-plane library and CLI";
      mainProgram = "qshell";
      platforms = lib.platforms.linux;
    };
  };

  updateGeneratedAbi = pkgs.writeShellApplication {
    name = "update-generated-abi";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
      pkgs.git
      pkgs.python3
    ];
    text = ''
      QSHELL_ROOT="$(git rev-parse --show-toplevel)"
      export QSHELL_ROOT
      exec bash "$QSHELL_ROOT/tools/update_generated_abi.sh" "$@"
    '';
  };

  # `nix fmt` under its former app name.
  formatContracts = treefmtEval.config.build.wrapper;
in
{
  inherit
    qshellEvaluation
    qshellHost
    updateGeneratedAbi
    formatContracts
    ;
}
