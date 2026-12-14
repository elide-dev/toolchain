# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Helpers for check.sh, sourced. Bash 3.2 compatible: Bazel may run tests with macOS /bin/bash.

# cf_note_has NOTES_TEXT FEATURE... — status 0 when `readelf -n` text has a control-flow property
# line ("x86 feature:", "AArch64 feature:" or llvm-readelf's "aarch64 feature:", any case) that
# lists every FEATURE. Other features on the line (PAC, GCS, ...) are allowed.
cf_note_has() {
  local text="$1" line label list f ok
  shift
  while IFS= read -r line; do
    label=$(printf '%s' "$line" | tr '[:upper:]' '[:lower:]')
    case "$label" in *"x86 feature:"*|*"aarch64 feature:"*) ;; *) continue ;; esac
    list=$(printf '%s' ",${label#*feature:}," | tr -d ' \t' | tr '[:lower:]' '[:upper:]')
    ok=1
    for f in "$@"; do
      case "$list" in *",$(printf '%s' "$f" | tr '[:lower:]' '[:upper:]'),"*) ;; *) ok=0 ;; esac
    done
    [ "$ok" = 1 ] && return 0
  done <<EOT
$text
EOT
  return 1
}

# is_bitcode FILE — status 0 for LLVM bitcode: raw ("BC" 0xC0DE) or the wrapper clang emits
# for Darwin targets (0x0B17C0DE, little-endian).
is_bitcode() {
  case "$(od -An -tx1 -N4 "$1" 2>/dev/null | tr -d ' \n')" in
    4243c0de|dec0170b) return 0 ;;
    *) return 1 ;;
  esac
}
