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
message("*** QShell resident service with loopback vFPGA ***")

# The resident service uses one aggregate host stream, one privileged control
# target, and one reconfigurable application. U280 additionally terminates the
# proven QSFP1 peer endpoint in the resident service; V80 remains peer-disabled.
set(EN_STRM 1)
set(N_STRM_AXI 1)
set(EN_PEER 0)
set(PEER_BACKEND "none")
set(QSHELL_SERVICE_PEER_ARGUMENTS "")
if(FDEV_NAME STREQUAL "u280")
    set(EN_PEER 1)
    list(APPEND QSHELL_SERVICE_PEER_ARGUMENTS PEER_ENDPOINTS)
    if(SIM_EXTERNAL_DYNAMIC_SERVICE)
        set(PEER_BACKEND "host_stream")
        set(N_STRM_AXI 2)
    else()
        set(PEER_BACKEND "aurora_qsfp1")
    endif()
endif()
set(EN_MEM 0)
set(EN_RDMA 0)
set(EN_TCP 0)
set(N_REGIONS 1)
set(N_CONFIG 1)
# The static prerequisite is implemented as a monolithic design. Application
# partial reconfiguration is enabled only after that routed static checkpoint
# is imported by the shell build.
if(BUILD_STATIC)
    set(EN_PR 0)
else()
    set(EN_PR 1)
endif()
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
        ${QSHELL_SERVICE_PEER_ARGUMENTS}
        SOURCES
            "${CMAKE_CURRENT_SOURCE_DIR}/src/abi/hdl/00_qshell_pkg.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/control/hdl/qshell_route_config.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/control/hdl/qshell_frame_config.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/abi/hdl/qshell_record_first_beat.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_correction_ownership.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_peer_ingress.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_record_arbiter.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_axis_elastic_buffer.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_peer_egress.sv"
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
    "Space-separated Coyote application source directories for config 0"
)
validation_checks_hw()
load_apps(
    VFPGA_C0_0 "${QSHELL_APPLICATION_SOURCE_DIRS}"
)
create_hw()
