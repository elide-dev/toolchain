#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Check the actual extracted package in a Visual Studio x64 developer environment.
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/common.sh
source "$ROOT_DIR/scripts/lib/common.sh"
# shellcheck source=versions.env
source "$ROOT_DIR/versions.env"
archive=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
(cd "$(dirname "$archive")" && sha256sum -c "$(basename "$archive").sha256")
work=$(mktemp -d)
trap 'cd "$ROOT_DIR" && rm -rf "$work"' EXIT
cd "$work"
tar -xJf "$archive"
root="$work/elide-toolchain"
bin="$root/bin"
dll="$root/lib/LLVM-C.dll"
require_cmd cl.exe cygpath
[[ -s "$dll" && -s "$root/lib/LLVM-C.lib" ]] || die 'missing LLVM-C.dll or import library'
[[ $("$bin/llvm-config.exe" --version | tr -d '\r') == "$LLVM_VERSION" ]] || die 'wrong LLVM version'
[[ $("$bin/llvm-config.exe" --host-target | tr -d '\r') == x86_64-*-windows-msvc* ]] || die 'expected MSVC x64'

# Check the public DLL after linking, independently of the CMake .def generation.
sed -nE 's/^[[:space:]]*\(elide_llvm_c_fn\) (LLVM[A-Za-z0-9_]+),[[:space:]]*$/\1/p' \
  "$ROOT_DIR/seam/llvm-c/llvm_c_facade.c" | LC_ALL=C sort > expected.txt
"$bin/llvm-readobj.exe" --coff-exports "$dll" | tr -d '\r' |
  awk '$1 == "Name:" {print $2}' | LC_ALL=C sort > actual.txt
[[ -s expected.txt ]] || die 'empty C binding'
diff -u expected.txt actual.txt
"$bin/llvm-readobj.exe" --coff-imports "$dll" > imports.txt
if grep -Ei 'Name: (MSVCP|VCRUNTIME|ucrtbase|api-ms-win-crt-|zlib|zstd|libLLVM)' imports.txt; then
  die 'unexpected runtime library import'
fi

# Exercise the same C binding as the Unix checks against the shipped headers, import
# library and DLL. Run from the extraction directory, independent of the build tree.
PATH="$(dirname "$(command -v cl.exe)"):$root/lib:$PATH"
MSYS2_ARG_CONV_EXCL='*' cl.exe /nologo /std:c11 /MT "/I$(cygpath -m "$root/include")" \
  "$(cygpath -m "$ROOT_DIR/tests/fixtures/llvm-c.c")" "$(cygpath -m "$root/lib/LLVM-C.lib")" /Feprobe.exe
./probe.exe

# Compile and run a statepoint-bearing COFF object through the packaged tools.
cat > entry.ll <<'IR'
target triple = "x86_64-pc-windows-msvc"
declare i32 @answer()
define i32 @start() gc "statepoint-example" {
  %value = call i32 @answer() "statepoint-id"="4101404306310001"
  %exit = sub i32 %value, 42
  ret i32 %exit
}
IR
cat > answer.s <<'ASM'
.text
.globl answer
answer:
  movl $42, %eax
  retq
ASM
"$bin/llvm-mc.exe" -triple=x86_64-pc-windows-msvc -filetype=obj answer.s -o answer.obj
"$bin/llvm-link.exe" entry.ll -o linked.bc
"$bin/opt.exe" -passes=rewrite-statepoints-for-gc linked.bc -o optimized.bc
"$bin/llc.exe" -filetype=obj optimized.bc -o entry.obj
"$bin/llvm-readobj.exe" --stackmap entry.obj > maps.txt
grep -F 'Record ID: 4101404306310001' maps.txt
"$bin/llvm-objcopy.exe" --remove-section=.llvm_stackmaps entry.obj stripped.obj
"$bin/llvm-readobj.exe" --sections stripped.obj > sections.txt
if grep -F '.llvm_stackmaps' sections.txt; then die 'stack maps survived stripping'; fi
"$bin/llvm-nm.exe" stripped.obj > symbols.txt
grep -F ' T start' symbols.txt
"$bin/llvm-objdump.exe" --disassemble stripped.obj
MSYS2_ARG_CONV_EXCL='*' "$bin/lld-link.exe" /entry:start /subsystem:console /nodefaultlib \
  /out:standalone.exe stripped.obj answer.obj
./standalone.exe
log "Verified $(basename "$archive")"
