cmake_minimum_required(VERSION 3.15...3.27)
project(qshell VERSION 0.1.0 LANGUAGES CXX)

option(QSHELL_BUILD_CLI "Build the qshell command-line tool" ON)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Choose the type of build." FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS Debug Release MinSizeRel RelWithDebInfo)
endif()

add_library(qshell_host STATIC src/qshell.cpp)
target_include_directories(qshell_host PUBLIC
  $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
  $<INSTALL_INTERFACE:include>)
target_compile_features(qshell_host PUBLIC cxx_std_17)
set_target_properties(qshell_host PROPERTIES POSITION_INDEPENDENT_CODE ON)

if(QSHELL_BUILD_CLI)
  add_executable(qshell src/main.cpp)
  target_link_libraries(qshell PRIVATE qshell_host)
  install(TARGETS qshell RUNTIME DESTINATION bin)
endif()

install(TARGETS qshell_host ARCHIVE DESTINATION lib LIBRARY DESTINATION lib RUNTIME DESTINATION bin)
install(DIRECTORY include/ DESTINATION include)

include(CTest)
if(BUILD_TESTING)
  add_executable(qshell-host-test tests/qshell_test.cpp)
  target_link_libraries(qshell-host-test PRIVATE qshell_host)
  add_test(NAME qshell-host-test COMMAND qshell-host-test)
endif()
