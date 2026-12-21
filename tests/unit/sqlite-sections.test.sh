#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"
# shellcheck source=scripts/verify/checks.sh
source "$ROOT_DIR/scripts/verify/checks.sh"

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/llvm-readelf" <<'SH'
#!/bin/sh
cat "$2"
SH
chmod +x "$T/bin/llvm-readelf"
triple=aarch64-unknown-linux-musl
lib="$T/sysroot/$triple/usr/lib"
mkdir -p "$lib"

verify_sections() {
  printf '%s\n' "[1] $1 PROGBITS" "[2] $2 PROGBITS" "[3] $3 NOBITS" \
    '[4] .data..L_MergedGlobals PROGBITS' '[5] .rela.text.sqlite3_open_v2 RELA' \
    > "$lib/libsqlite3elide.a"
  check_sqlite_sections "$T" "$triple"
  [ "$VERIFY_FAILURES" -eq 0 ]
}

assert_ok verify_sections .text.sqlite3_open_v2 .rodata.sqlite3_version .bss.sqlite3_temp_directory
assert_fails verify_sections .text .rodata.sqlite3_version .bss.sqlite3_temp_directory
assert_fails verify_sections .text.sqlite3_open_v2 .rodata .bss.sqlite3_temp_directory
assert_fails verify_sections .text.sqlite3_open_v2 .rodata.sqlite3_version .bss
finish
