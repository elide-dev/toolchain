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
t="$(bundle_triple_for_libc gnu)"; s="$(sysroot_of "$t")"; cpu="$(triple_cpu "$t")"
for f in usr/lib/libc.so.6 usr/lib/libc.so usr/lib/libc.a usr/lib/crt1.o usr/lib/libc_nonshared.a usr/include/stdio.h "$(glibc_loader "$cpu")"; do
  assert_file "$s/$f"
done
assert_contains "$(readelf -V "$s/usr/lib/libc.so.6")" "GLIBC_$GLIBC_FLOOR" "libc.so.6 defines the floor"
# Upstream aarch64 glibc 2.17 exports _mcount@@GLIBC_2.18 (only -pg code references it).
nm="$STAGE1_DIR/bin/llvm-nm"
newer="$("$nm" -D --defined-only "$s/usr/lib/libc.so.6" | awk '{print $NF}' | grep -E '@@?GLIBC_[0-9]' \
  | grep -v '^GLIBC_' | grep -v '^_mcount@' | while IFS= read -r sym; do
    v="${sym##*GLIBC_}"; if version_lt "$GLIBC_FLOOR" "$v"; then echo "$sym"; fi; done)"
assert_eq "$newer" "" "libc.so.6 defines nothing above the floor"
assert_contains "$(cat "$s/usr/lib/libc.so")" "AS_NEEDED ( /usr/lib/libpthread.so.0 /usr/lib/libdl.so.2 )" "-lc provides libpthread/libdl"
assert_not_contains "$(cat "$s/usr/lib/libc.so" "$s/usr/lib/libpthread.so")" "lib64" "linker scripts use /usr/lib"
loader_target="$(readlink "$s/$(glibc_loader "$cpu")" || true)"
assert_not_contains "x$loader_target" "x/" "loader link is relative"
assert_file "$OUT_DIR/glibc-files.txt"
glist="$(cat "$OUT_DIR/glibc-files.txt")"
assert_contains "$glist" "usr/lib/libc.so.6" "glibc-files.txt lists libc.so.6"
assert_not_contains "$glist" "usr/lib/libcrypto.a" "glibc-files.txt omits component libcrypto.a"
assert_not_contains "$glist" "usr/lib/libzstd.a" "glibc-files.txt omits component libzstd.a"
assert_eq "$(cat "$s/usr/lib/libgcc_s.so" 2>/dev/null)" "GROUP(-lunwind -lclang_rt.builtins)" "libgcc_s.so provides libunwind and compiler-rt builtins"
assert_not_contains "$(cat "$OUT_DIR/glibc-files.txt")" "usr/lib/libgcc_s.so" "libgcc_s.so is not exempted as a glibc file"
# Issue #78: the startup objects are rebuilt with the control-flow note and are no longer exempt.
# shellcheck source=scripts/verify/hardening.sh
source "$ROOT_DIR/scripts/verify/hardening.sh"
assert_file "$OUT_DIR/glibc-crt-symbols.txt"
for f in $(glibc_crt_files "$cpu"); do
  assert_fails grep -qxF "usr/lib/$f" "$OUT_DIR/glibc-files.txt"
  case "$f" in
    *.o) assert_ok cf_note_ok "$cpu" "$("$STAGE1_DIR/bin/llvm-readelf" -n "$s/usr/lib/$f")" ;;
  esac
done
assert_eq "$(glibc_crt_symtab_files "$STAGE1_DIR/bin/llvm-readelf" "$s/usr/lib" "$cpu")" \
  "$(cat "$OUT_DIR/glibc-crt-symbols.txt")" "rebuilt startup objects keep the RPM symbol tables"
tmp="$(mktemp -d)"
echo 'int main(void){return 0;}' > "$tmp/t.c"
assert_ok gcc --sysroot="$s" "$tmp/t.c" -o "$tmp/t"
assert_ok "$tmp/t"
rm -rf "$tmp"
finish
