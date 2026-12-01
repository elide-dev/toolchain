#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
#
# Links libLLVM-C.so, a shared library with LLVM's C API, from a toolchain's static LLVM archives:
# llvm_c_facade.c references every function llvm_c.seam binds, --gc-sections drops the rest, and
# libLLVM-C.map exports only LLVM* (LLVM's C++ symbols and libc++ stay internal).
#
# Usage: build-libLLVM-C.sh <elide-toolchain dir> <output dir>
set -euo pipefail
toolchain=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
version=$("${toolchain}/bin/llvm-config" --version)
soname="libLLVM-C.so.${version%.*}"
mapfile -t libs < <("${toolchain}/bin/llvm-config" --libfiles core bitreader bitwriter analysis target \
  x86 aarch64 passes object linker support irreader | tr ' ' '\n')
"${toolchain}/bin/clang" -O2 -fPIC -shared -fuse-ld=lld -I"${toolchain}/include" -Wno-deprecated-declarations \
  -o "${out}/${soname}" "${here}/llvm_c_facade.c" \
  -Wl,--start-group "${libs[@]}" -Wl,--end-group -Wl,--gc-sections \
  -Wl,--version-script="${here}/libLLVM-C.map" -Wl,-soname,"${soname}" \
  -L"${toolchain}/lib" -stdlib=libc++ -lc++ -lrt -ldl -lm -lz -lpthread
"${toolchain}/bin/llvm-strip" --strip-unneeded "${out}/${soname}"
ln -sf "${soname}" "${out}/libLLVM-C.so"
echo "${out}/${soname}"
