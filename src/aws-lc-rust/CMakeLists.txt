# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
cmake_minimum_required(VERSION 3.20)
project(ElideAwsLcBindings LANGUAGES NONE)

# Reuse the matching upstream generator without rebuilding AWS-LC or writing
# to the installed sysroot. Its header discovery expects a source tree layout.
get_filename_component(prefix "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
set(AWSLC_SOURCE_DIR "${CMAKE_CURRENT_BINARY_DIR}/source")
set(AWSLC_BINARY_DIR "${CMAKE_CURRENT_BINARY_DIR}")
file(MAKE_DIRECTORY "${AWSLC_SOURCE_DIR}/cmake")
file(CREATE_LINK "${prefix}/include" "${AWSLC_SOURCE_DIR}/include" SYMBOLIC)
configure_file(rust_wrapper.h.in source/cmake/rust_wrapper.h.in COPYONLY)
find_program(BINDGEN_EXECUTABLE bindgen REQUIRED)
set(RUST_BINDINGS_TARGET_VERSION "1.70")
include(rust_bindings.cmake)
generate_rust_wrapper_header()
generate_rust_bindings(
  OUTPUT_FILE "${AWSLC_BINARY_DIR}/aws_lc_bindings.rs"
  INCLUDE_DIRS "${prefix}/include"
  INCLUDE_SSL
)
