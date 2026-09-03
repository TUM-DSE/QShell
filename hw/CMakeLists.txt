# CMake configuration for the resident QShell service and loopback vFPGA.
cmake_minimum_required(VERSION 3.15)

if(DEFINED ENV{COYOTE_ROOT} AND EXISTS "$ENV{COYOTE_ROOT}/cmake")
    set(CYT_DIR "$ENV{COYOTE_ROOT}")
else()
    set(CYT_DIR "${CMAKE_SOURCE_DIR}/../../../")
endif()
list(APPEND CMAKE_MODULE_PATH "${CYT_DIR}/cmake")
find_package(CoyoteHW REQUIRED)

project(qshell-fpga)
message("*** QShell resident QSH2 service with loopback vFPGA ***")

# The resident service uses one aggregate host stream, one privileged control
# target, and one or two simulated application services. Board packages remain
# fixed to the proven single-region topology; the second region is a structural
# simulation boundary only until a physical topology is separately defined.
set(QSHELL_SERVICE_SLOTS 1 CACHE STRING
    "Number of QShell application-service slots (one, or two in simulation)")
if(NOT QSHELL_SERVICE_SLOTS MATCHES "^[12]$")
    message(FATAL_ERROR "QSHELL_SERVICE_SLOTS must be 1 or 2")
endif()
if(QSHELL_SERVICE_SLOTS GREATER 1 AND NOT SIM_EXTERNAL_DYNAMIC_SERVICE)
    message(FATAL_ERROR
        "Multi-service QShell topology is simulation-only; no board floorplan is defined")
endif()
set(EN_STRM 1)
set(N_STRM_AXI 1)
set(EN_MEM 0)
set(EN_RDMA 0)
set(EN_TCP 0)
set(N_REGIONS ${QSHELL_SERVICE_SLOTS})
set(N_CONFIG 1)
set(EN_PR 1)
set(BUILD_OPT 1)
set(EN_TIMING_CHECK 1)

# Application DFX needs a board-specific RP. Versal does not support Coyote's
# nested shell/application DFX mode, so only the application remains an RP.
if(FDEV_NAME STREQUAL "u280")
    set(EN_SHELL_PBLOCK 1)
    set(FPLAN_PATH "${CMAKE_CURRENT_SOURCE_DIR}/floorplans/qshell_u280.xdc")
elseif(FDEV_NAME STREQUAL "v80")
    set(EN_SHELL_PBLOCK 0)
    set(FPLAN_PATH "${CMAKE_CURRENT_SOURCE_DIR}/floorplans/qshell_v80.xdc")
else()
    message(FATAL_ERROR "QShell MVP hardware supports only FDEV_NAME=u280 or v80")
endif()

# BUILD_APP imports the resident service identity and ABI from the exact shell
# package. Only shell/static builds own and register the implementation sources.
if(NOT BUILD_APP)
    register_dynamic_service(
        NAME qshell
        TOP qshell_dynamic_service
        ABI 2
        CONTROL_ABI qshell-control
        SLOT_STATUS
        SOURCES
            "${CMAKE_CURRENT_SOURCE_DIR}/src/control/hdl/qshell_route_config.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/control/hdl/qshell_frame_config.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/abi/hdl/qshell_record_first_beat.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_correction_ownership.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/control/hdl/qshell_control_target.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_event_counter_bank.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_latency_statistics.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_route_dispatcher.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_record_scheduler.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_correction_router.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_pauli_frame_store.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_pauli_frame_commit.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_dynamic_service.sv"
        INCLUDE_DIRS
            "${CMAKE_CURRENT_SOURCE_DIR}/src/abi/hdl"
        INIT_TCL
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/init_ip.tcl"
    )
endif()

# Keep registration before validation: validation verifies service ownership and
# service-aware simulation constraints. Config 0 is the stable loopback seed by
# default. Simulation packages may point this cache variable at a downstream
# application's source directories in a composed, immutable source tree.
set(
    QSHELL_APPLICATION_SOURCE_DIRS
    "src/app/service src/abi"
    CACHE STRING
    "Space-separated Coyote application source directories for config 0, slot 0"
)
set(
    QSHELL_APPLICATION_SOURCE_DIRS_SLOT_1
    "${QSHELL_APPLICATION_SOURCE_DIRS}"
    CACHE STRING
    "Space-separated Coyote application source directories for config 0, simulated slot 1"
)
validation_checks_hw()
if(QSHELL_SERVICE_SLOTS EQUAL 1)
    load_apps(
        VFPGA_C0_0 "${QSHELL_APPLICATION_SOURCE_DIRS}"
    )
else()
    load_apps(
        VFPGA_C0_0 "${QSHELL_APPLICATION_SOURCE_DIRS}"
        VFPGA_C0_1 "${QSHELL_APPLICATION_SOURCE_DIRS_SLOT_1}"
    )
endif()
create_hw()
