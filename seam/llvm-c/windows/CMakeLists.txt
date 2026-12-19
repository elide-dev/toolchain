# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
#
# Configured inside the pinned LLVM build as LLVM_EXTERNAL_PROJECTS=elidellvmc.
# The module definition file makes every C import a link-time requirement. The
# compiler and link options, static CRT and libraries all come from this build.
if(NOT MSVC OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
  message(FATAL_ERROR "The LLVM C tools package requires a Windows x64 developer environment")
endif()

set(facade "${CMAKE_CURRENT_SOURCE_DIR}/../llvm_c_facade.c")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${facade}")
file(STRINGS "${facade}" imports REGEX "\\(elide_llvm_c_fn\\) LLVM")
if(NOT imports)
  message(FATAL_ERROR "No LLVM C imports in ${facade}")
endif()
set(exports "LIBRARY LLVM-C\nEXPORTS\n")
foreach(line IN LISTS imports)
  if(NOT line MATCHES "^ +\\(elide_llvm_c_fn\\) (LLVM[A-Za-z0-9_]+),$")
    message(FATAL_ERROR "Unexpected LLVM C import: ${line}")
  endif()
  string(APPEND exports "  ${CMAKE_MATCH_1}\n")
endforeach()
set(def "${CMAKE_CURRENT_BINARY_DIR}/LLVM-C.def")
file(WRITE "${def}" "${exports}")
add_library(ElideLLVMC SHARED abi.cpp "${def}")
# Keep the output separate from LLVM's own optional LLVM-C target.
set_target_properties(ElideLLVMC PROPERTIES
  OUTPUT_NAME LLVM-C
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/elide"
  ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/elide")
llvm_map_components_to_libnames(libs
  Core BitReader BitWriter Analysis Target X86 AArch64 Passes Object Linker Support IRReader)
target_link_libraries(ElideLLVMC PRIVATE ${libs})
