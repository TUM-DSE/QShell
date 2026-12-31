# CMake configuration for the resident QShell service and loopback vFPGA.
cmake_minimum_required(VERSION 3.15)

if(DEFINED ENV{COYOTE_ROOT} AND EXISTS "$ENV{COYOTE_ROOT}/cmake")
    set(CYT_DIR "$ENV{COYOTE_ROOT}")
else()
    set(CYT_DIR "${CMAKE_SOURCE_DIR}/../../../")
endif()
list(APPEND CMAKE_MODULE_PATH "${CYT_DIR}/cmake")
# The host issues every descriptor on gateway vFPGA 0 and QShell moves the
# records to other regions and their corrections back to vFPGA 0. Coyote's
# per-vFPGA credits in the application wrappers would hold that traffic, so
# multi-region builds forward the wrappers' host streams by default and QShell
# provides the flow control. One region keeps the credits: its wrapper is the
# gateway. Coyote declares the cache option with a default of OFF, so the
# multi-region default must exist before Coyote is loaded. Builds may still
# select OFF explicitly, for example a shell whose application images all
# forward their own host streams.
if(N_REGIONS GREATER 1)
    option(
        EN_USER_HOST_FORWARD
        "Forward application host streams without per-vFPGA credits"
        ON
    )
endif()
find_package(CoyoteHW REQUIRED)

project(qshell-fpga)
message("*** QShell resident QSH2 service with loopback vFPGA ***")

option(
    QSHELL_STATIC_ONLY_BUILD
    "Configure only the Coyote static layer and registered co-processor provider"
    OFF
)
option(
    QSHELL_PACKED_HOST_RETURN
    "Build the opt-in aligned QShell host-replay return image"
    OFF
)
option(
    QSHELL_SLOT_TRACE_FIFO
    "Use the lightweight in-order per-slot FIFO trace backend"
    OFF
)
option(
    QSHELL_RESIDUAL_FORWARDING
    "Build the resident service with residual-syndrome forwarding between decoding windows"
    OFF
)
set(
    QSHELL_SHELL_IDENTITY
    ""
    CACHE STRING
    "Shell identity reported by the control registers (64 lowercase hexadecimal digits; empty: none)"
)
if(NOT QSHELL_SHELL_IDENTITY STREQUAL "" AND
   NOT QSHELL_SHELL_IDENTITY MATCHES "^[0-9a-f]+$")
    message(FATAL_ERROR "QSHELL_SHELL_IDENTITY must be 64 lowercase hexadecimal digits")
endif()
if(NOT QSHELL_SHELL_IDENTITY STREQUAL "")
    string(LENGTH "${QSHELL_SHELL_IDENTITY}" qshell_shell_identity_length)
    if(NOT qshell_shell_identity_length EQUAL 64)
        message(FATAL_ERROR "QSHELL_SHELL_IDENTITY must be 64 lowercase hexadecimal digits")
    endif()
endif()
if(QSHELL_STATIC_ONLY_BUILD AND NOT BUILD_STATIC)
    message(FATAL_ERROR "QSHELL_STATIC_ONLY_BUILD requires BUILD_STATIC=1")
endif()
if(QSHELL_PACKED_HOST_RETURN AND (QSHELL_STATIC_ONLY_BUILD OR BUILD_APP))
    message(FATAL_ERROR
        "QSHELL_PACKED_HOST_RETURN must be selected when building the resident shell image")
endif()
if(QSHELL_RESIDUAL_FORWARDING AND (QSHELL_PACKED_HOST_RETURN OR QSHELL_SLOT_TRACE_FIFO))
    message(FATAL_ERROR
        "QSHELL_RESIDUAL_FORWARDING has no packed-return or trace-FIFO service top")
endif()

# The resident service uses one aggregate host gateway, one privileged control
# target and the declared application regions. Card memory and networking
# remain absent. A Coyote peer link (EN_PEER=1) is an optional second record
# source and correction destination of the same service.
set(EN_STRM 1)
set(N_STRM_AXI 1)
set(EN_MEM 0)
set(EN_RDMA 0)
set(EN_TCP 0)
# N_REGIONS is supplied by the generic region layout, or defaults to one in
# Coyote. QShell does not assign physical size classes or a fixed slot count.
set(N_CONFIG 1)
if(N_REGIONS GREATER 1)
    if(NOT FDEV_NAME STREQUAL "v80")
        message(FATAL_ERROR "Multi-region QShell physical layouts require V80")
    endif()
    if(FPLAN_PATH STREQUAL "0")
        message(FATAL_ERROR "Multi-region QShell requires an explicit region layout")
    endif()
    if(N_COPROCESSOR_PORTS GREATER 0 OR EN_V80_R5_PROVIDER)
        message(FATAL_ERROR "Co-processor QShell configurations require one region")
    endif()
endif()
if(EN_PEER)
    if(N_REGIONS GREATER 1 OR N_COPROCESSOR_PORTS GREATER 0 OR EN_V80_R5_PROVIDER)
        message(FATAL_ERROR "The QShell peer link is supported in the single-region host composition")
    endif()
    if(QSHELL_PACKED_HOST_RETURN OR QSHELL_SLOT_TRACE_FIFO)
        message(FATAL_ERROR "The QShell peer link does not support the packed-return or trace-FIFO images")
    endif()
    # Peer records reach the application without a host DMA descriptor, so the
    # gateway wrapper must not hold them behind per-vFPGA host credits.
    set(EN_USER_HOST_FORWARD 1)
endif()
if(BUILD_STATIC)
    set(EN_PR 0)
else()
    set(EN_PR 1)
endif()
set(BUILD_OPT 1)
set(EN_TIMING_CHECK 1)

if(EN_V80_R5_PROVIDER)
    set(N_COPROCESSOR_PORTS 1)
    if(NOT BUILD_APP)
        register_coprocessor_provider(
            NAME v80-r5-0
            TOP r5_coprocessor_provider_stack
            ENDPOINT_ID 1
            PROCESSOR_CLASS r5
            RUNTIME_ABI baremetal
            FIRMWARE_ABI coyote-r5-provider-mmio-v1
            STREAM_ABI 1
            MMIO_ABI 1
        )
    endif()
endif()

# Application DFX needs a board-specific RP. Versal does not support Coyote's
# nested shell/application DFX mode, so only the application remains an RP.
if(FDEV_NAME STREQUAL "u280")
    if(NOT QSHELL_STATIC_ONLY_BUILD)
        set(EN_SHELL_PBLOCK 1)
        if(FPLAN_PATH STREQUAL "0")
            set(FPLAN_PATH "${CMAKE_CURRENT_SOURCE_DIR}/floorplans/qshell_u280.xdc")
        endif()
    endif()
elseif(FDEV_NAME STREQUAL "v80")
    if(QSHELL_STATIC_ONLY_BUILD)
        # The reusable static checkpoint removes inst_shell after routing.
        # Keep that partition physically isolated while producing the locked
        # checkpoint; otherwise static and shell logic can share one Versal
        # SLICE and update_design cannot safely black-box the shell.
        set(EN_SHELL_PBLOCK 1)
    else()
        # Nested shell/application DFX is unsupported on Versal. The composed
        # shell keeps only the application region reconfigurable.
        set(EN_SHELL_PBLOCK 0)
        if(FPLAN_PATH STREQUAL "0")
            set(FPLAN_PATH "${CMAKE_CURRENT_SOURCE_DIR}/floorplans/qshell_v80.xdc")
        endif()
    endif()
else()
    message(FATAL_ERROR "QShell MVP hardware supports only FDEV_NAME=u280 or v80")
endif()

# BUILD_APP imports the resident service identity and ABI from the exact shell
# package. Shell builds and full project preflights register the implementation
# sources; a static-only provider build deliberately excludes resident QShell.
if(NOT BUILD_APP AND NOT QSHELL_STATIC_ONLY_BUILD)
    set(QSHELL_SERVICE_TOP qshell_dynamic_service)
    if(QSHELL_SLOT_TRACE_FIFO)
        set(QSHELL_SERVICE_TOP qshell_dynamic_service_fifo)
    endif()
    if(QSHELL_PACKED_HOST_RETURN)
        set(QSHELL_SERVICE_TOP qshell_dynamic_service_packed)
        if(QSHELL_SLOT_TRACE_FIFO)
            set(QSHELL_SERVICE_TOP qshell_dynamic_service_packed_fifo)
        endif()
    endif()
    if(QSHELL_RESIDUAL_FORWARDING)
        set(QSHELL_SERVICE_TOP qshell_dynamic_service_residual_forwarding)
    endif()
    set(QSHELL_DYNAMIC_SERVICE_SOURCES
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
        "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_residual_syndromes.sv"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_pauli_frame_commit.sv"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_slot_link.sv"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_stream_skid_stage.sv"
        "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_dynamic_service.sv"
    )
    if(QSHELL_SLOT_TRACE_FIFO)
        list(APPEND QSHELL_DYNAMIC_SERVICE_SOURCES
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_slot_boundary_trace.sv"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_slot_boundary_trace_fifo.sv")
    endif()
    if(QSHELL_PACKED_HOST_RETURN)
        list(APPEND QSHELL_DYNAMIC_SERVICE_SOURCES
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_dynamic_service_packed.sv")
    endif()
    set(QSHELL_SERVICE_PEER_OPTION "")
    if(EN_PEER)
        set(QSHELL_SERVICE_TOP qshell_peer_dynamic_service)
        set(QSHELL_SERVICE_PEER_OPTION PEER_ENDPOINTS)
        list(APPEND QSHELL_DYNAMIC_SERVICE_SOURCES
            "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/hdl/qshell_peer_service.sv")
    endif()
    # The shell identity reaches the control target as a Verilog define of
    # the shell project, set from the service's INIT_TCL.
    set(QSHELL_SERVICE_INIT_TCL "${CMAKE_CURRENT_SOURCE_DIR}/src/shell/init_ip.tcl")
    if(NOT QSHELL_SHELL_IDENTITY STREQUAL "")
        set(QSHELL_SERVICE_INIT_TCL "${CMAKE_CURRENT_BINARY_DIR}/qshell_service_init.tcl")
        file(WRITE "${QSHELL_SERVICE_INIT_TCL}"
            "source {${CMAKE_CURRENT_SOURCE_DIR}/src/shell/init_ip.tcl}\n"
            "set qshell_sources [get_filesets sources_1]\n"
            "set qshell_defines [get_property verilog_define $qshell_sources]\n"
            "lappend qshell_defines QSHELL_SHELL_IDENTITY=${QSHELL_SHELL_IDENTITY}\n"
            "set_property verilog_define $qshell_defines $qshell_sources\n"
            "puts \"QShell shell identity ${QSHELL_SHELL_IDENTITY}\"\n")
    endif()
    register_dynamic_service(
        NAME qshell
        TOP ${QSHELL_SERVICE_TOP}
        ABI 2
        CONTROL_ABI qshell-control
        SLOT_STATUS
        ${QSHELL_SERVICE_PEER_OPTION}
        SOURCES ${QSHELL_DYNAMIC_SERVICE_SOURCES}
        INCLUDE_DIRS
            "${CMAKE_CURRENT_SOURCE_DIR}/src/abi/hdl"
        INIT_TCL
            "${QSHELL_SERVICE_INIT_TCL}"
    )
endif()

# Keep registration before validation: validation verifies service ownership and
# service-aware simulation constraints. Config 0 is the stable loopback seed by
# default. Simulation packages may point this cache variable at a downstream
# application's source directories in a composed, immutable source tree.
if(QSHELL_STATIC_ONLY_BUILD)
    set(QSHELL_DEFAULT_APPLICATION_SOURCE_DIRS "static-fixture")
elseif(N_COPROCESSOR_PORTS GREATER 0)
    set(
        QSHELL_DEFAULT_APPLICATION_SOURCE_DIRS
        "src/app/coprocessor-loopback src/app/service src/abi"
    )
else()
    set(
        QSHELL_DEFAULT_APPLICATION_SOURCE_DIRS
        "src/app/service src/abi"
    )
endif()
set(
    QSHELL_APPLICATION_SOURCE_DIRS
    "${QSHELL_DEFAULT_APPLICATION_SOURCE_DIRS}"
    CACHE STRING
    "Space-separated Coyote application source directories for config 0"
)
validation_checks_hw()
set(QSHELL_APPLICATIONS "")
math(EXPR QSHELL_LAST_REGION "${N_REGIONS} - 1")
foreach(region RANGE 0 ${QSHELL_LAST_REGION})
    set(
        QSHELL_APPLICATION_SOURCE_DIRS_${region}
        "${QSHELL_APPLICATION_SOURCE_DIRS}"
        CACHE STRING
        "Space-separated Coyote application source directories for region ${region}"
    )
    list(APPEND QSHELL_APPLICATIONS
        VFPGA_C0_${region} "${QSHELL_APPLICATION_SOURCE_DIRS_${region}}")
endforeach()
load_apps(${QSHELL_APPLICATIONS})
create_hw()
