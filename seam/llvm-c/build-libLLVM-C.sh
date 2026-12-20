#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
#
# Links a shared library with LLVM's C API, from a toolchain's static LLVM archives:
# llvm_c_facade.c references every function llvm_c.seam binds, --gc-sections drops the rest, and
# libLLVM-C.map exports only LLVM* (LLVM's C++ symbols and libc++ stay internal).
#
# Usage: build-libLLVM-C.sh <elide-toolchain dir> <output dir> [<compression lib dir>]
#
# On Linux, LLVMSupport needs zlib and zstd. They are linked statically from <compression lib dir>
# (libz.a, libzstd.a): stage 40 passes the out/<os>-<arch>/llvm-deps/lib that LLVM itself was
# linked against; the default is the toolchain's gnu sysroot. `llvm-config --system-libs` is not
# used: it names the build machine's absolute libzstd.a path (elide-dev/toolchain#59).
# -z defs fails the link if anything is left unresolved instead of shipping a library that fails
# to load.
set -euo pipefail
toolchain=$(cd "$1" && pwd)
mkdir -p "$2"
out=$(cd "$2" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
version=$("${toolchain}/bin/llvm-config" --version)
mapfile -t libs < <("${toolchain}/bin/llvm-config" --libfiles core bitreader bitwriter analysis target \
  x86 aarch64 passes object linker support irreader | tr ' ' '\n')

if [ "$(uname -s)" = Darwin ]; then
  # Stage 10 uses the platform zlib and libc++, with LLVM_ENABLE_ZSTD=OFF.
  # Restrict the public ABI to the same C symbols the generated facade binds.
  name="libLLVM-C.${version%.*}.dylib"
  exports="$(mktemp)"
  trap 'rm -f "$exports"' EXIT
  sed -n 's/^import [^ ]* symbol=\([^ ]*\).*/_\1/p' "${here}/llvm_c.seam" | LC_ALL=C sort -u > "$exports"
  test -s "$exports"
  "${toolchain}/bin/arm64-apple-darwin-clang" -O2 -dynamiclib -I"${toolchain}/include" \
    -Wno-deprecated-declarations -o "${out}/${name}" "${here}/llvm_c_facade.c" "${libs[@]}" \
    -Wl,-install_name,"@rpath/${name}" -Wl,-exported_symbols_list,"$exports" \
    -Wl,-undefined,error -Wl,-dead_strip \
    -lc++ -lz -lm -lcurses -framework CoreFoundation
  # Stage 10 compiles LLVM with -g. Keep its archive member references until
  # stage 90 runs dsymutil. Passing -S to ld64.lld drops the entire debug map.
  if ! "${toolchain}/bin/dsymutil" --symtab "${out}/${name}" | LC_ALL=C grep -E 'N_OSO.*libLLVMCore\.a\(' >/dev/null; then
    echo "build-libLLVM-C.sh: ${name} has no debug map for LLVMCore" >&2
    exit 1
  fi
  ln -sf "${name}" "${out}/libLLVM-C.dylib"
  echo "${out}/${name}"
  exit 0
fi

deps="${3:-${toolchain}/sysroot/$("${toolchain}/bin/clang" -print-target-triple)/usr/lib}"
for a in libz.a libzstd.a; do
  [ -f "${deps}/${a}" ] || { echo "build-libLLVM-C.sh: missing ${deps}/${a}" >&2; exit 1; }
done
soname="libLLVM-C.so.${version%.*}"
"${toolchain}/bin/clang" -O2 -fPIC -shared -fuse-ld=lld -I"${toolchain}/include" -Wno-deprecated-declarations \
  -o "${out}/${soname}" "${here}/llvm_c_facade.c" \
  -Wl,--start-group "${libs[@]}" "${deps}/libzstd.a" "${deps}/libz.a" -Wl,--end-group -Wl,--gc-sections \
  -Wl,--version-script="${here}/libLLVM-C.map" -Wl,-soname,"${soname}" -Wl,-z,defs -Wl,--build-id=sha1 \
  -L"${toolchain}/lib" -stdlib=libc++ -lc++ -lrt -ldl -lm -lpthread
"${toolchain}/bin/llvm-strip" --strip-unneeded "${out}/${soname}"
ln -sf "${soname}" "${out}/libLLVM-C.so"
echo "${out}/${soname}"
