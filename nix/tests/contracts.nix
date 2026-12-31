# ABI generation, decoder contracts and C++ formatting.
q:
let
  inherit (q)
    lib
    pkgs
    qshellContractSource
    ;

  abiGeneratedCheck =
    pkgs.runCommand "qshell-abi-generated-check"
      {
        nativeBuildInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.diffutils
          pkgs.git
          pkgs.gnugrep
          pkgs.python3
        ];
        src = qshellContractSource;
      }
      ''
        export QSHELL_ROOT="$src"
        bash "$src/tools/update_generated_abi.sh" --check
        if grep -R -n -E 'abi_v[0-9]|QSHELL_V[0-9]|_v[0-9]|_V[0-9]|qshell-control-v[0-9]' \
            "$src/abi" "$src/contracts" "$src/docs/reference" \
            "$src/include" "$src/hw" "$src/tests" "$src/tools"; then
          echo "version-suffixed QShell ABI symbol remains" >&2
          exit 1
        fi
        if grep -R -n -E '\bqshell_pkg\b|QSHELL_RECORD_ABI_VERSION|QSHELL_ABI_(LSB|W)|QSHELL_FLAG_CORRECTION' \
            "$src/abi" "$src/contracts" "$src/docs/reference" \
            "$src/include" "$src/hw" "$src/tests" "$src/tools"; then
          echo "legacy QShell ABI compatibility definition remains" >&2
          exit 1
        fi
        touch "$out"
      '';

  decoderContractCheck =
    pkgs.runCommand "qshell-decoder-contract-check"
      {
        nativeBuildInputs = [ pkgs.python3Packages.jsonschema ];
        src = qshellContractSource;
      }
      ''
        python3 - "$src" <<'PY'
        import copy
        import json
        import pathlib
        import sys
        import jsonschema

        root = pathlib.Path(sys.argv[1])
        schema = json.loads((root / "contracts/decoder-contract.schema.json").read_text())
        validator = jsonschema.Draft202012Validator(schema)
        fixtures = sorted((root / "contracts/fixtures").glob("*.json"))
        assert {path.name for path in fixtures} == {
            "loopback.json",
            "synthetic-exclusive-d3.json",
            "synthetic-host-assisted-d3.json",
            "hybrid-coprocessor.json",
        }
        values = []
        for fixture in fixtures:
            value = json.loads(fixture.read_text())
            validator.validate(value)
            values.append(value)

        generic = copy.deepcopy(values[0])
        generic["service"]["family"] = "future-decoder-family"
        validator.validate(generic)

        by_name = {value["service"]["name"]: value for value in values}
        invalid_values = []
        unknown = copy.deepcopy(values[0])
        unknown["unknown"] = True
        invalid_values.append(unknown)
        wrong_class = copy.deepcopy(values[0])
        wrong_class["correction_interface"]["record_classes"] = ["syndrome"]
        invalid_values.append(wrong_class)
        unbounded_exclusive = copy.deepcopy(by_name["synthetic-exclusive-d3"])
        unbounded_exclusive["queue_model"]["max_streams"] = 2
        invalid_values.append(unbounded_exclusive)
        version_two_without_coprocessor = copy.deepcopy(by_name["qshell-loopback"])
        version_two_without_coprocessor["contract_version"] = 2
        invalid_values.append(version_two_without_coprocessor)
        missing_coprocessor = copy.deepcopy(by_name["hybrid-coprocessor-fixture"])
        del missing_coprocessor["auxiliary"]["coprocessor"]
        invalid_values.append(missing_coprocessor)
        for invalid in invalid_values:
            assert not validator.is_valid(invalid)
        PY
        touch "$out"
      '';

  contractFormattingCheck =
    pkgs.runCommand "qshell-contract-formatting-check"
      {
        nativeBuildInputs = [ pkgs.clang-tools ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../include/qshell/abi.hpp
            ../../include/qshell/admission_executor.hpp
            ../../include/qshell/reference_model.hpp
            ../../include/qshell/control.hpp
            ../../include/qshell/control_plane_driver.hpp
            ../../include/qshell/decoder_catalog.hpp
            ../../include/qshell/evaluation.hpp
            ../../include/qshell/host_os.hpp
            ../../include/qshell/registry.hpp
            ../../src/abi.cpp
            ../../src/admission_executor.cpp
            ../../src/control.cpp
            ../../src/control_plane_driver.cpp
            ../../src/decoder_catalog.cpp
            ../../src/evaluate.cpp
            ../../src/evaluation.cpp
            ../../src/evaluation_io.cpp
            ../../src/host_os.cpp
            ../../src/reference_model.cpp
            ../../src/registry.cpp
            ../../tests/abi_test.cpp
            ../../tests/admission_executor_test.cpp
            ../../tests/control_test.cpp
            ../../tests/control_plane_driver_test.cpp
            ../../tests/decoder_catalog_test.cpp
            ../../tests/evaluation_test.cpp
            ../../tests/host_os_test.cpp
            ../../tests/reference_model_test.cpp
            ../../tests/registry_test.cpp
          ];
        };
      }
      ''
        find "$src" -type f \( -name '*.cpp' -o -name '*.hpp' \) -print0 \
          | xargs -0 clang-format --dry-run --Werror
        touch "$out"
      '';
in
{
  inherit
    abiGeneratedCheck
    decoderContractCheck
    contractFormattingCheck
    ;
}
