#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# bzl/tests/cf_note.sh: the note parser and bitcode check behind the Bazel rules' check.sh.
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"
# shellcheck source=bzl/tests/cf_note.sh
source "$ROOT_DIR/bzl/tests/cf_note.sh"
T="$(mktemp -d)"

note() { # LABEL_AND_FEATURES — readelf -n text with one GNU property note
  printf 'Displaying notes found in: .note.gnu.property\n  Owner                Data size \tDescription\n  GNU                  0x00000010\tNT_GNU_PROPERTY_TYPE_0 (property note)\n    Properties:    %s\n' "$1"
}

# llvm-readelf on linux-arm64 (PR #85 CI): lowercase label, extra GCS.
llvm_arm=$(note 'aarch64 feature: BTI, PAC, GCS')
assert_ok cf_note_has "$llvm_arm" BTI
assert_ok cf_note_has "$llvm_arm" BTI PAC
assert_fails cf_note_has "$llvm_arm" IBT
# GNU readelf spelling.
gnu_arm=$(note 'AArch64 feature: BTI, PAC')
assert_ok cf_note_has "$gnu_arm" BTI
assert_fails cf_note_has "$(note 'AArch64 feature: PAC')" BTI
# x86_64: both features required, extras allowed, a prefix of a token is not a match.
x86=$(note 'x86 feature: IBT, SHSTK')
assert_ok cf_note_has "$x86" IBT SHSTK
assert_ok cf_note_has "$(note 'x86 feature: IBT, SHSTK, LAM_U57')" IBT SHSTK
assert_fails cf_note_has "$(note 'x86 feature: IBT')" IBT SHSTK
assert_fails cf_note_has "$(note 'x86 feature: IBTX, SHSTK')" IBT SHSTK
# The feature list must be on a control-flow line, not anywhere in the text.
assert_fails cf_note_has "$(note 'x86 ISA needed: x86-64-baseline') BTI IBT SHSTK" IBT
assert_fails cf_note_has "" BTI

# Bitcode: raw, and the Darwin wrapper clang emits for arm64-apple-darwin.
printf 'BC\300\336rest' > "$T/raw.bc"
printf '\336\300\027\013rest' > "$T/wrapped.bc"
printf '\177ELFrest' > "$T/native.o"
assert_ok is_bitcode "$T/raw.bc"
assert_ok is_bitcode "$T/wrapped.bc"
assert_fails is_bitcode "$T/native.o"
assert_fails is_bitcode "$T/missing.o"

rm -rf "$T"
finish
