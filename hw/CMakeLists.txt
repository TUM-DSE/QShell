# CMake configuration for the QShell FPGA-side Coyote build.
cmake_minimum_required(VERSION 3.5)

if(DEFINED ENV{COYOTE_ROOT} AND EXISTS "$ENV{COYOTE_ROOT}/cmake")
    set(CYT_DIR $ENV{COYOTE_ROOT})
else()
    set(CYT_DIR ${CMAKE_SOURCE_DIR}/../../../)
endif()
set(CMAKE_MODULE_PATH ${CMAKE_MODULE_PATH} ${CYT_DIR}/cmake)
find_package(CoyoteHW REQUIRED)

project(qshell-fpga)
message("*** QShell FPGA shell with loopback service ***")

# Host streams carry canonical QShell records into and out of the shell.
set(EN_STRM 1)
set(N_STRM_AXI 1)

# Keep the first QShell FPGA milestone independent of card/HBM memory.
set(EN_MEM 0)

# One vFPGA region with a statically instantiated loopback service slot.
set(N_REGIONS 1)

# Match the Coyote flows used by the existing decoder integrations.
set(BUILD_OPT 1)

validation_checks_hw()

load_apps(
    VFPGA_C0_0 "src"
)

create_hw()
