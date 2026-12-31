# Source trees of the host programs, the ABI/contracts and the FPGA designs.
q:
let
  inherit (q)
    lib
    ;

  qshellEvaluationSource = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../CMakeLists.txt
      ../include/qshell/abi.hpp
      ../include/qshell/evaluation.hpp
      ../include/qshell/host_os.hpp
      ../include/qshell/qshell_abi_generated.hpp
      ../include/qshell/reference_model.hpp
      ../src/abi.cpp
      ../src/evaluate.cpp
      ../src/evaluation.cpp
      ../src/evaluation_io.cpp
      ../src/host_os.cpp
      ../src/reference_model.cpp
      ../tests/evaluation_test.cpp
      ../tests/fixtures/evaluation
    ];
  };

  qshellHostSource = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../CMakeLists.txt
      ../contracts
      ../include
      ../src
      ../tests
    ];
  };

  qshellAbiSource = lib.fileset.toSource {
    root = ../hw;
    fileset = ../hw/src/abi;
  };

  qshellContractSource = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../abi
      ../contracts
      ../docs/reference
      ../tools/generate_abi.py
      ../tools/update_generated_abi.sh
      ../include/qshell/qshell_abi_generated.hpp
      ../tests/generated/qshell_golden_fixtures.hpp
      ../hw/src/abi/hdl/qshell_abi_generated.svh
      ../hw/tests/qshell_golden_fixtures.svh
    ];
  };

  qshellShellHwSource = lib.fileset.toSource {
    root = ../hw;
    fileset = lib.fileset.unions [
      ../hw/CMakeLists.txt
      ../hw/floorplans
      ../hw/src/abi
      ../hw/src/control
      ../hw/src/shell
      ../hw/src/app/service
    ];
  };

  qshellProviderShellHwSource = lib.fileset.toSource {
    root = ../hw;
    fileset = lib.fileset.unions [
      ../hw/CMakeLists.txt
      ../hw/floorplans
      ../hw/src/abi
      ../hw/src/control
      ../hw/src/shell
      ../hw/src/app/service
      ../hw/src/app/coprocessor-loopback
    ];
  };

  qshellV80CoprocessorStaticHwSource = lib.fileset.toSource {
    root = ../hw;
    fileset = lib.fileset.unions [
      ../hw/CMakeLists.txt
      ../hw/static-fixture
    ];
  };

  qshellLoopbackAppHwSource = lib.fileset.toSource {
    root = ../hw;
    fileset = lib.fileset.unions [
      ../hw/CMakeLists.txt
      ../hw/src/abi
      ../hw/src/app/service
    ];
  };
in
{
  inherit
    qshellEvaluationSource
    qshellHostSource
    qshellAbiSource
    qshellContractSource
    qshellShellHwSource
    qshellProviderShellHwSource
    qshellV80CoprocessorStaticHwSource
    qshellLoopbackAppHwSource
    ;
}
