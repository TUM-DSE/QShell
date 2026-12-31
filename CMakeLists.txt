cmake_minimum_required(VERSION 3.15...3.27)
project(qshell VERSION 0.1.0 LANGUAGES CXX)

if(POLICY CMP0167)
  cmake_policy(SET CMP0167 NEW)
endif()

option(QSHELL_BUILD_CLI "Build the qshell command-line tool" ON)
option(QSHELL_EVALUATION_ONLY "Build only the portable evaluation simulator" OFF)
option(EN_SIM "Enable simulation mode for Coyote" OFF)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Choose the type of build." FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS Debug Release MinSizeRel RelWithDebInfo)
endif()

if(QSHELL_EVALUATION_ONLY)
  find_package(nlohmann_json CONFIG REQUIRED)

  add_library(qshell_evaluation STATIC
    src/abi.cpp
    src/reference_model.cpp
    src/host_os.cpp
    src/evaluation.cpp
    src/evaluation_io.cpp)
  target_include_directories(qshell_evaluation PUBLIC
    $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
    $<INSTALL_INTERFACE:include>)
  target_compile_features(qshell_evaluation PUBLIC cxx_std_17)
  target_link_libraries(qshell_evaluation PRIVATE nlohmann_json::nlohmann_json)
  set_target_properties(qshell_evaluation PROPERTIES POSITION_INDEPENDENT_CODE ON)

  if(QSHELL_BUILD_CLI)
    add_executable(qshell-evaluate src/evaluate.cpp)
    target_link_libraries(qshell-evaluate PRIVATE qshell_evaluation)
    install(TARGETS qshell-evaluate RUNTIME DESTINATION bin)
  endif()

  install(TARGETS qshell_evaluation ARCHIVE DESTINATION lib LIBRARY DESTINATION lib)
  install(FILES
    include/qshell/abi.hpp
    include/qshell/evaluation.hpp
    include/qshell/host_os.hpp
    include/qshell/qshell_abi_generated.hpp
    include/qshell/reference_model.hpp
    DESTINATION include/qshell)

  include(CTest)
  if(BUILD_TESTING)
    add_executable(qshell-evaluation-test tests/evaluation_test.cpp)
    target_compile_definitions(qshell-evaluation-test PRIVATE
      QSHELL_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}")
    target_compile_options(qshell-evaluation-test PRIVATE -UNDEBUG)
    target_link_libraries(qshell-evaluation-test PRIVATE qshell_evaluation)
    add_test(NAME qshell-evaluation-test COMMAND qshell-evaluation-test)
  endif()

  return()
endif()

if(DEFINED ENV{COYOTE_ROOT})
  set(CYT_DIR $ENV{COYOTE_ROOT})
else()
  set(CYT_DIR ${CMAKE_SOURCE_DIR}/../coyote)
endif()

if(EN_SIM)
  add_subdirectory(${CYT_DIR}/sim/sw ${CMAKE_BINARY_DIR}/coyote)
else()
  add_subdirectory(${CYT_DIR}/sw ${CMAKE_BINARY_DIR}/coyote)
endif()

find_package(Boost CONFIG REQUIRED COMPONENTS program_options)
find_package(nlohmann_json CONFIG REQUIRED)

add_library(qshell_host STATIC
  src/qshell.cpp
  src/abi.cpp
  src/control.cpp
  src/reference_model.cpp
  src/pauli_frame.cpp
  src/host_os.cpp
  src/decoder_catalog.cpp
  src/registry.cpp
  src/admission_executor.cpp
  src/control_plane_driver.cpp
  src/coyote_transport.cpp
  src/peer.cpp
  src/replay_validation.cpp
  src/replay_manifest.cpp
  src/hardware_test_results.cpp
  src/decoder_service.cpp
  src/service_client.cpp
  src/service_server.cpp)
target_include_directories(qshell_host PUBLIC
  $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
  $<INSTALL_INTERFACE:include>)
target_compile_features(qshell_host PUBLIC cxx_std_17)
target_link_libraries(qshell_host PUBLIC Coyote nlohmann_json::nlohmann_json)
set_target_properties(qshell_host PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(qshell_evaluation STATIC
  src/evaluation.cpp
  src/evaluation_io.cpp)
target_include_directories(qshell_evaluation PUBLIC
  $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
  $<INSTALL_INTERFACE:include>)
target_compile_features(qshell_evaluation PUBLIC cxx_std_17)
target_link_libraries(qshell_evaluation PUBLIC qshell_host PRIVATE nlohmann_json::nlohmann_json)
set_target_properties(qshell_evaluation PROPERTIES POSITION_INDEPENDENT_CODE ON)

if(QSHELL_BUILD_CLI)
  add_executable(qshell src/main.cpp src/replay.cpp src/mixed_replay.cpp
    src/windowed_replay.cpp src/peer_cli.cpp src/service_cli.cpp)
  target_link_libraries(qshell PRIVATE qshell_host Boost::program_options)
  add_executable(qshelld src/qshelld.cpp)
  target_link_libraries(qshelld PRIVATE qshell_host Boost::program_options)
  add_executable(qshell-evaluate src/evaluate.cpp)
  target_link_libraries(qshell-evaluate PRIVATE qshell_evaluation)
  install(TARGETS qshell qshelld qshell-evaluate RUNTIME DESTINATION bin)
endif()

install(TARGETS qshell_host qshell_evaluation ARCHIVE DESTINATION lib LIBRARY DESTINATION lib RUNTIME DESTINATION bin)
install(DIRECTORY include/ DESTINATION include)

include(CTest)
if(BUILD_TESTING)
  add_executable(qshell-host-test tests/qshell_test.cpp)
  target_link_libraries(qshell-host-test PRIVATE qshell_host)
  add_test(NAME qshell-host-test COMMAND qshell-host-test)

  add_executable(qshell-replay-validation-test tests/replay_validation_test.cpp)
  target_link_libraries(qshell-replay-validation-test PRIVATE qshell_host)
  add_test(NAME qshell-replay-validation-test COMMAND qshell-replay-validation-test)

  add_executable(qshell-replay-manifest-test tests/replay_manifest_test.cpp)
  target_link_libraries(qshell-replay-manifest-test PRIVATE qshell_host)
  add_test(NAME qshell-replay-manifest-test COMMAND qshell-replay-manifest-test)

  add_executable(qshell-hardware-test-results-test tests/hardware_test_results_test.cpp)
  target_compile_options(qshell-hardware-test-results-test PRIVATE -UNDEBUG)
  target_link_libraries(qshell-hardware-test-results-test PRIVATE qshell_host nlohmann_json::nlohmann_json)
  add_test(NAME qshell-hardware-test-results-test COMMAND qshell-hardware-test-results-test)

  add_executable(qshell-abi-test tests/abi_test.cpp)
  target_include_directories(qshell-abi-test PRIVATE tests/generated)
  target_link_libraries(qshell-abi-test PRIVATE qshell_host)
  add_test(NAME qshell-abi-test COMMAND qshell-abi-test)

  add_executable(qshell-peer-test tests/peer_test.cpp)
  target_compile_options(qshell-peer-test PRIVATE -UNDEBUG)
  target_link_libraries(qshell-peer-test PRIVATE qshell_host)
  add_test(NAME qshell-peer-test COMMAND qshell-peer-test)

  add_executable(qshell-control-test tests/control_test.cpp)
  target_link_libraries(qshell-control-test PRIVATE qshell_host)
  add_test(NAME qshell-control-test COMMAND qshell-control-test)

  add_executable(qshell-slot-trace-analysis-test tests/slot_trace_analysis_test.cpp)
  target_link_libraries(qshell-slot-trace-analysis-test PRIVATE qshell_host)
  add_test(NAME qshell-slot-trace-analysis-test COMMAND qshell-slot-trace-analysis-test)

  add_executable(qshell-reference-model-test tests/reference_model_test.cpp)
  target_link_libraries(qshell-reference-model-test PRIVATE qshell_host)
  add_test(NAME qshell-reference-model-test COMMAND qshell-reference-model-test)

  add_executable(qshell-pauli-frame-test tests/pauli_frame_test.cpp)
  target_link_libraries(qshell-pauli-frame-test PRIVATE qshell_host)
  add_test(NAME qshell-pauli-frame-test COMMAND qshell-pauli-frame-test)

  add_executable(qshell-host-os-test tests/host_os_test.cpp)
  target_link_libraries(qshell-host-os-test PRIVATE qshell_host)
  add_test(NAME qshell-host-os-test COMMAND qshell-host-os-test)

  add_executable(qshell-decoder-catalog-test tests/decoder_catalog_test.cpp)
  target_compile_definitions(qshell-decoder-catalog-test PRIVATE
    QSHELL_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}")
  target_link_libraries(qshell-decoder-catalog-test PRIVATE qshell_host)
  add_test(NAME qshell-decoder-catalog-test COMMAND qshell-decoder-catalog-test)

  add_executable(qshell-registry-test tests/registry_test.cpp)
  target_link_libraries(qshell-registry-test PRIVATE qshell_host)
  add_test(NAME qshell-registry-test COMMAND qshell-registry-test)

  add_executable(qshell-admission-executor-test tests/admission_executor_test.cpp)
  target_link_libraries(qshell-admission-executor-test PRIVATE qshell_host)
  add_test(NAME qshell-admission-executor-test COMMAND qshell-admission-executor-test)

  add_executable(qshell-control-plane-driver-test tests/control_plane_driver_test.cpp)
  target_link_libraries(qshell-control-plane-driver-test PRIVATE qshell_host)
  add_test(NAME qshell-control-plane-driver-test COMMAND qshell-control-plane-driver-test)

  add_executable(qshell-evaluation-test tests/evaluation_test.cpp)
  target_compile_definitions(qshell-evaluation-test PRIVATE
    QSHELL_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}")
  target_link_libraries(qshell-evaluation-test PRIVATE qshell_evaluation)
  add_test(NAME qshell-evaluation-test COMMAND qshell-evaluation-test)

  add_executable(qshell-decoder-service-test tests/decoder_service_test.cpp)
  target_link_libraries(qshell-decoder-service-test PRIVATE qshell_host)
  add_test(NAME qshell-decoder-service-test COMMAND qshell-decoder-service-test)

  foreach(test_target IN ITEMS
      qshell-host-test
      qshell-abi-test
      qshell-replay-validation-test
      qshell-replay-manifest-test
      qshell-hardware-test-results-test
      qshell-control-test
      qshell-reference-model-test
      qshell-pauli-frame-test
      qshell-host-os-test
      qshell-decoder-catalog-test
      qshell-registry-test
      qshell-admission-executor-test
      qshell-control-plane-driver-test
      qshell-evaluation-test
      qshell-decoder-service-test)
    target_compile_options(${test_target} PRIVATE -UNDEBUG)
  endforeach()
endif()
