#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"
[ "$HOST_OS" = linux ] || { echo "skip: linux only"; exit 0; }
b="$BUNDLE_DIR/bin"
for f in clang clang++ clangd ld.lld llvm-ar llvm-nm llvm-ranlib llvm-objcopy llvm-strip llvm-readelf \
         llvm-bolt perf2bolt merge-fdata llvm-profgen llvm-profdata llvm-dwarfdump llvm-dwp; do
  assert_file "$b/$f"
done
assert_fails test -e "$b/lldb"
assert_contains "$("$b/clang" --version)" "clang version $LLVM_VERSION"
assert_contains "$("$b/clangd" --version)" "clangd version $LLVM_VERSION"
assert_contains "$("$b/clang" -print-targets)" " wasm32 " "clang has WebAssembly"
assert_file "$b/wasm-ld"
for f in "$b/clang" "$b/clangd" "$b/ld.lld" "$b/llvm-bolt"; do
  assert_eq "$(glibc_floor_violations "$(readlink -f "$f")")" "" "$f within glibc floor"
  libs="$(needed_libs "$(readlink -f "$f")")"
  assert_not_contains "$libs" "libstdc++" "$f has no libstdc++"
  assert_not_contains "$libs" "libgcc_s" "$f has no libgcc_s"
  assert_not_contains "$libs" "libLLVM" "$f does not need libLLVM.so"
done
llvm_c="$BUNDLE_DIR/lib/libLLVM-C.so.${LLVM_VERSION%.*}"
assert_file "$llvm_c"
assert_eq "$(readlink "$BUNDLE_DIR/lib/libLLVM-C.so")" "$(basename "$llvm_c")" "libLLVM-C.so symlink"
assert_eq "$(glibc_floor_violations "$llvm_c")" "" "libLLVM-C within glibc floor"
assert_not_contains "$(needed_libs "$llvm_c")" "libstdc++" "libLLVM-C has no libstdc++"
tmp="$(mktemp -d)"
t="$(bundle_triple_for_libc gnu)"
assert_ok "$b/$t-clang" -g -Wl,--compress-debug-sections=zstd "$ROOT_DIR/tests/fixtures/hello.c" -o "$tmp/z"
for t in $ALL_TARGETS; do
  static=""; [ "$(triple_libc "$t")" = musl ] && static=-static
  # shellcheck disable=SC2086
  assert_ok "$b/$t-clang++" $static "$ROOT_DIR/tests/fixtures/hello.cpp" -o "$tmp/cxx-$t"
  assert_eq "$("$tmp/cxx-$t")" "hello from elide-toolchain"
done
rm -rf "$tmp"
finish
