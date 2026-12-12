#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"
ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 ELIDE_OUT_DIR="$(mktemp -d)"
export ELIDE_HOST_OS ELIDE_HOST_ARCH ELIDE_OUT_DIR
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"

gnu="$(target_cflags x86_64-unknown-linux-gnu)"
musl="$(target_cflags x86_64-unknown-linux-musl)"
assert_not_contains "$gnu" "pack-relative-relocs" "gnu drops DT_RELR below glibc 2.36"
assert_contains "$musl" "-Wl,-z,pack-relative-relocs" "musl keeps DT_RELR"
assert_contains "$gnu" "-march=x86-64-v3 -mtune=znver3" "arch override applied last"
assert_contains "$gnu" "$(read_flag_file "$ROOT_DIR/cflags.local/base.txt" | awk '{print $1}')" "cflags.local overlay applied"
assert_contains "$(target_exe_ldflags x86_64-unknown-linux-musl)" "-static"
assert_not_contains "$(target_exe_ldflags x86_64-unknown-linux-gnu)" "-static"
assert_not_contains "$(target_ldflags x86_64-unknown-linux-musl)" " -static"

assert_contains "$(target_ldflags x86_64-unknown-linux-gnu)" "-Wl,--build-id=sha1" "ELF shared peers have identities"
assert_contains "$(target_ldflags aarch64-unknown-linux-musl)" "-Wl,--build-id=sha1" "musl shared peers have identities"
assert_not_contains "$(target_ldflags arm64-apple-darwin)" "--build-id" "ELF option never reaches Darwin"

# Control-flow markers: CET comes from the shared cflags profile (and arch_flags), BTI/PAC from the
# arm64 profile; darwin gets neither from arch_flags.
assert_contains " $(profile_flags linux amd64) " " -fcf-protection=full " "cflags linux-amd64 profile enables CET"
assert_not_contains "$(read_flag_file "$ROOT_DIR/cflags/labs.disabled.txt")" "-fcf-protection" "CET is no longer parked"
assert_contains "$gnu" "-fcf-protection=full" "gnu components are CET-marked"
assert_contains "$musl" "-fcf-protection=full" "musl components are CET-marked"
assert_contains "$(target_cflags aarch64-unknown-linux-gnu)" "-mbranch-protection=standard" "arm64 components get BTI/PAC"
assert_not_contains "$(target_cflags aarch64-unknown-linux-gnu)" "-fcf-protection" "no CET flag on arm64"
assert_not_contains "$(target_cflags arm64-apple-darwin)" "cf-protection" "darwin gets no CET flag"

darwin="$(target_cflags arm64-apple-darwin)"
assert_contains "$darwin" "-mcpu=apple-m1" "darwin uses the profile's cpu flag"
assert_not_contains "$darwin" "-march=x86-64" "no linux arch override on darwin"

for flags in "$gnu" "$musl" "$darwin"; do
  assert_contains "$flags" "-fPIC" "components use shared-library-safe codegen"
  assert_not_contains "$flags" "-fPIE" "PIE must not override PIC"
  assert_not_contains "$flags" "-fpie" "small PIE must not override PIC"
done
assert_eq "$(drop_pie_codegen -O3 -fPIC -fPIE -fpie -flto=thin)" "-O3 -fPIC -flto=thin"

# The filter only knows the standalone spelling; guard against the profile changing it.
others="$(grep -h 'pack-relative-relocs' "$ROOT_DIR"/cflags/*.txt | sed 's/#.*//' | grep -v '^[[:space:]]*$' | grep -vx -- '-Wl,-z,pack-relative-relocs' || true)"
assert_eq "$others" "" "cflags profile spells DT_RELR only as a standalone token"

for unsafe in -fexperimental-relative-c++-abi-vtables -fmerge-all-constants -mgfni -mvaes -msha -maes -mpclmul -mrdrnd; do
  assert_not_contains "$gnu" "$unsafe" "portable C++ ABI and advertised x86-64-v3 floor"
done
assert_contains "$gnu" "-fstack-protector-strong" "retain strong stack canaries"
assert_contains "$gnu" "-flto=thin" "retain ThinLTO"
assert_contains "$gnu" "-Wl,-z,relro" "retain RELRO"
assert_contains "$gnu" "-Wl,-z,now" "retain eager binding"

GLIBC_FLOOR=2.36
assert_contains "$(target_cflags x86_64-unknown-linux-gnu)" "pack-relative-relocs" "kept when floor >= 2.36"

finish
