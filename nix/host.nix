# Host programs: the QShell CLI/library, the portable evaluator and the ABI tools.
q:
let
  inherit (q)
    coyoteRoot
    lib
    pkgs
    qshellEvaluationSource
    qshellHostSource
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

  qshellHost = pkgs.stdenv.mkDerivation {
    pname = "qshell-host";
    version = "0.1.0";
    src = qshellHostSource;

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
      pkgs.pkg-config
      pkgs.patchelf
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
      mkdir -p $out/lib $out/libexec
      mv $out/bin/qshell $out/libexec/qshell
      mv $out/bin/qshelld $out/libexec/qshelld
      mv $out/bin/qshell-evaluate $out/libexec/qshell-evaluate

      copied=0
      while IFS= read -r -d $'\0' lib_file; do
        cp -d "$lib_file" $out/lib/
        copied=$((copied + 1))
      done < <(find . \( -type f -o -type l \) -path '*/coyote/*.so*' -print0)

      if [ "$copied" -eq 0 ]; then
        echo "ERROR: no Coyote shared libraries were found under the build tree." >&2
        exit 1
      fi

      lib_path="$out/lib:${
        lib.makeLibraryPath [
          pkgs.boost
          pkgs.stdenv.cc.cc
        ]
      }"
      patchelf --set-rpath "$lib_path" $out/libexec/qshell
      patchelf --set-rpath "$lib_path" $out/libexec/qshelld
      patchelf --set-rpath "$lib_path" $out/libexec/qshell-evaluate

      for so in $out/lib/*.so*; do
        [ -e "$so" ] || continue
        if [ -f "$so" ]; then
          patchelf --set-rpath "$lib_path" "$so" || true
        fi
      done

      for program in qshell qshelld qshell-evaluate; do
        cat > $out/bin/$program <<EOF
      #!${pkgs.runtimeShell}
      set -euo pipefail
      export LD_LIBRARY_PATH="$out/lib:\''${LD_LIBRARY_PATH:-}"
      exec $out/libexec/$program "\$@"
      EOF
        chmod +x $out/bin/$program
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

  formatContracts = pkgs.writeShellApplication {
    name = "format-contracts";
    runtimeInputs = [
      pkgs.clang-tools
      pkgs.git
    ];
    text = ''
      root="$(git rev-parse --show-toplevel)"
      clang-format -i \
        "$root/include/qshell/abi.hpp" \
        "$root/include/qshell/admission_executor.hpp" \
        "$root/include/qshell/control.hpp" \
        "$root/include/qshell/control_plane_driver.hpp" \
        "$root/include/qshell/decoder_catalog.hpp" \
        "$root/include/qshell/evaluation.hpp" \
        "$root/include/qshell/host_os.hpp" \
        "$root/include/qshell/reference_model.hpp" \
        "$root/include/qshell/registry.hpp" \
        "$root/src/abi.cpp" \
        "$root/src/admission_executor.cpp" \
        "$root/src/control.cpp" \
        "$root/src/control_plane_driver.cpp" \
        "$root/src/decoder_catalog.cpp" \
        "$root/src/evaluate.cpp" \
        "$root/src/evaluation.cpp" \
        "$root/src/evaluation_io.cpp" \
        "$root/src/host_os.cpp" \
        "$root/src/reference_model.cpp" \
        "$root/src/registry.cpp" \
        "$root/tests/abi_test.cpp" \
        "$root/tests/admission_executor_test.cpp" \
        "$root/tests/control_test.cpp" \
        "$root/tests/control_plane_driver_test.cpp" \
        "$root/tests/decoder_catalog_test.cpp" \
        "$root/tests/evaluation_test.cpp" \
        "$root/tests/host_os_test.cpp" \
        "$root/tests/reference_model_test.cpp" \
        "$root/tests/registry_test.cpp"
    '';
  };
in
{
  inherit
    qshellEvaluation
    qshellHost
    updateGeneratedAbi
    formatContracts
    ;
}
