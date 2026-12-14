#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# check.sh TRIPLE VERSION CF_REFERENCE READELF CF_PROBE LTO_PROBE HELLO_C HELLO_CC HELLO_CC_LTO
# Runs each hello binary and checks the control-flow note (x86_64 CET, aarch64 BTI) with readelf -n.
# CF_REFERENCE is the bundle's Scrt1.o (gnu) or "-": the note is required of every binary when
# that startup object carries it (marked startup objects, #78), else only reported.
set -euo pipefail
triple=$1 version=$2 cf_reference=$3 readelf=$4 cf_probe=$5 lto_probe=$6
shift 6
fail() { echo "FAIL: $*" >&2; exit 1; }

case "$triple" in
  x86_64-*-linux-*) features=(IBT SHSTK) ;;
  aarch64-*-linux-*) features=(BTI) ;;
  *) features=() ;;
esac

has_note() {
  local notes f
  notes=$("$readelf" -n "$1" 2>/dev/null | grep -E '(x86|AArch64) feature:' || true)
  for f in "${features[@]}"; do
    [[ "$notes" =~ (^|[^A-Z])$f([^A-Z]|$) ]] || return 1
  done
}

# The ThinLTO compile emits bitcode, not a native object.
[ "$(head -c 2 "$lto_probe")" = BC ] || fail "$lto_probe is not LLVM bitcode: thin_lto did not reach the compile"
echo "ok: thin_lto object is bitcode"

if [ "${#features[@]}" -gt 0 ]; then
  has_note "$cf_probe" || fail "$cf_probe lacks the ${features[*]} note; readelf: $("$readelf" -n "$cf_probe")"
  echo "ok: probe object carries ${features[*]}"
fi

cf_required=0
if [ "${#features[@]}" -gt 0 ] && [ "$cf_reference" != - ]; then
  [ -f "$cf_reference" ] || fail "$cf_reference (the bundle's Scrt1.o) is missing"
  if has_note "$cf_reference"; then
    cf_required=1
    echo "ok: the bundle's Scrt1.o carries ${features[*]}: required of every binary"
  else
    echo "info: the bundle's Scrt1.o lacks ${features[*]}: binaries are reported, not required"
  fi
fi

for bin in "$@"; do
  out=$("$bin") || fail "$bin exited $?"
  case "$out" in "hello from C"|"hello from C++") ;; *) fail "$bin printed '$out'" ;; esac
  echo "ok: $(basename "$bin") ran: $out"
  [ "${#features[@]}" -gt 0 ] || continue
  if has_note "$bin"; then
    echo "ok: $(basename "$bin") carries ${features[*]}"
  elif [ "$cf_required" = 1 ]; then
    fail "$bin lacks the ${features[*]} note (required: elide-toolchain $version $triple has marked startup objects)"
  else
    echo "info: $(basename "$bin") lacks the ${features[*]} note (not required for elide-toolchain $version $triple: its startup objects are unmarked)"
  fi
done
