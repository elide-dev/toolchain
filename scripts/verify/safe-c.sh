#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Verify a Safe C add-on archive over the bundle it pairs with (docs/safe-c.md, issue #82).
#
#   scripts/verify/safe-c.sh BUNDLE.tar.xz ADDON.tar.xz   bundle of the same version (its .sha256 is
#                                                         checked when present, e.g. a release build)
#   scripts/verify/safe-c.sh --pinned ADDON.tar.xz        the pinned SAFE_C_BUILD_BUNDLE for this host
#                                                         (fetched and checksum-verified)
#
# Both archives are extracted under a path with a space. For every triple of the bundle: clean C and
# C++ fixtures pass the checkers (-fsyntax-only, exit 0), and the canaries (tests/fixtures/safe-c/
# oob.c, uaf.c, dangling.cpp) are rejected with the Safe C diagnostic named by their
# `expect-error:` line (on an `error:` line), not for a missing header or a ClangIR not-yet-implemented path. Then the
# add-on's clang: glibc floor and no libstdc++/libgcc_s (Linux), the CET/BTI note unless its build
# bundle is listed in SAFE_C_CF_UNMARKED_BUNDLES, minos <= MACOS_MIN (darwin); the refusals (version skew, add-on missing);
# and the whole tree again after moving it to another path with a space.
# Sourceable: check_safe_c ROOT TRIPLE [LABEL] and check_safe_c_binary ROOT.

FIXTURES="${ROOT_DIR:-}/tests/fixtures/safe-c"
# ClangIR's not-yet-implemented reports ("ClangIR code gen Not Yet Implemented: ...", errorNYI).
SAFE_C_NYI='[Nn]ot [Yy]et [Ii]mplemented|NYI'

# safe_c_expect FIXTURE — the diagnostic substring a canary must produce.
safe_c_expect() { sed -n 's#^// expect-error: ##p' "$1" | head -n 1; }

# check_safe_c ROOT TRIPLE [LABEL]
check_safe_c() {
  local root="$1" t="$2" label="${3:+ ($3)}" tmp f fe out rc want
  tmp="$(mktemp -d)"
  for f in clean.c clean.cpp; do
    case "$f" in *.c) fe="$t-safecc" ;; *) fe="$t-safec++" ;; esac
    out="$("$root/bin/$fe" -fsyntax-only "$FIXTURES/$f" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ] && ! grep -q 'error:' <<< "$out" && ! grep -qE "$SAFE_C_NYI" <<< "$out"; then
      pass "safe-c clean $f $t$label"
    else
      fail "safe-c clean $f $t$label" "exit $rc: $(head -n 5 <<< "$out")"
    fi
  done
  # A consumer compiling (-c -o) instead of checking: works, documented as unsupported.
  if "$root/bin/$t-safecc" -c "$FIXTURES/clean.c" -o "$tmp/clean.o" >/dev/null 2>&1 && [ -s "$tmp/clean.o" ]; then
    pass "safe-c -c $t$label"
  else
    fail "safe-c -c $t$label" "$t-safecc -c clean.c failed"
  fi
  for f in oob.c uaf.c dangling.cpp; do
    case "$f" in *.c) fe="$t-safecc" ;; *) fe="$t-safec++" ;; esac
    want="$(safe_c_expect "$FIXTURES/$f")"
    out="$("$root/bin/$fe" -fsyntax-only "$FIXTURES/$f" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ]; then
      fail "safe-c canary $f $t$label" "accepted (want: $want)"
    elif grep -qE "$SAFE_C_NYI" <<< "$out"; then
      fail "safe-c canary $f $t$label" "ClangIR not-yet-implemented path, not a Safe C diagnostic: $(grep -E "$SAFE_C_NYI" <<< "$out" | head -n 3)"
    elif grep -qE "file not found|unknown argument|unsupported option" <<< "$out"; then
      fail "safe-c canary $f $t$label" "rejected for the wrong reason: $(head -n 5 <<< "$out")"
    elif grep 'error:' <<< "$out" | grep -qF -- "$want"; then
      pass "safe-c canary $f $t$label"
    else
      fail "safe-c canary $f $t$label" "no '$want': $(head -n 5 <<< "$out")"
    fi
  done
  rm -rf "$tmp"
}

# check_safe_c_binary ROOT — the add-on's clang obeys the bundle's floors and markers.
check_safe_c_binary() {
  local root="$1" bin="$1/libexec/safe-c/bin/clang" meta cf bb t v libs minos
  meta="$root/share/safe-c/safe-c.addon.json"
  cf="$(sed -n 's/^ *"cfMarkers": *"\([^"]*\)".*/\1/p' "$meta" | head -n 1)"
  bb="$(sed -n 's/^ *"buildBundle": *"\([^"]*\)".*/\1/p' "$meta" | head -n 1)"
  t="$(sed -n 's/^ *"defaultTriple": *"\([^"]*\)".*/\1/p' "$meta" | head -n 1)"
  if [ "$HOST_OS" = linux ]; then
    v="$(glibc_floor_violations "$bin")"
    libs=" $(needed_libs "$bin" | xargs) "
    case "$libs" in *" libstdc++"*|*" libgcc_s"*|*" libc++"*) v="$v needs$libs" ;; esac
    if [ -z "$v" ]; then pass "safe-c glibc floor"; else fail "safe-c glibc floor" "$v"; fi
    if cf_note_ok "$(triple_cpu "$t")" "$("$(readelf_bin)" -n "$bin" 2>/dev/null)"; then
      pass "safe-c control-flow note ($(cf_marker_features "$(triple_cpu "$t")"))"
    elif [ "$cf" = unavailable ] && safe_c_cf_unmarked_allowed "$bb"; then
      warn "safe-c clang has no control-flow note: build bundle $bb predates marked runtimes (cfMarkers: unavailable, SAFE_C_CF_UNMARKED_BUNDLES)"
      printf 'skip  safe-c control-flow note: build bundle predates CET/BTI-marked runtimes\n'
    else
      fail "safe-c control-flow note" "missing $(cf_marker_features "$(triple_cpu "$t")") (cfMarkers: ${cf:-unset}, build bundle ${bb:-unset} not in SAFE_C_CF_UNMARKED_BUNDLES)"
    fi
  else
    minos="$(vtool -show-build "$bin" 2>/dev/null | awk '/minos/ && !m {m = $2} END {print m}')"
    if [ -n "$minos" ] && ! version_lt "$MACOS_MIN" "$minos"; then pass "safe-c macos minos $minos"
    else fail "safe-c macos minos" "minos '${minos:-unknown}', floor $MACOS_MIN"; fi
  fi
  if "$bin" --version 2>/dev/null | grep -q 'Elide Safe C'; then pass "safe-c clang --version"
  else fail "safe-c clang --version" "$("$bin" --version 2>&1 | head -n 2)"; fi
}

# check_safe_c_refusals ROOT — exit 2 with a clear message on version skew and without the add-on.
check_safe_c_refusals() {
  local root="$1" t meta out rc
  meta="$root/share/safe-c/safe-c.addon.json"
  t="$(sed -n 's/^ *"defaultTriple": *"\([^"]*\)".*/\1/p' "$meta" | head -n 1)"
  cp "$meta" "$meta.orig"
  sed 's/^\( *"version": *"\)[^"]*/\11999.1.0/' "$meta.orig" > "$meta"
  out="$("$root/bin/$t-safecc" -fsyntax-only "$FIXTURES/clean.c" 2>&1)"; rc=$?
  if [ "$rc" -eq 2 ] && grep -q "1999.1.0" <<< "$out"; then pass "safe-c refuses another bundle version"
  else fail "safe-c refuses another bundle version" "exit $rc: $out"; fi
  mv "$meta.orig" "$meta"
  mv "$root/libexec/safe-c" "$root/libexec/safe-c.away"
  out="$("$root/bin/safec++" -fsyntax-only "$FIXTURES/clean.cpp" 2>&1)"; rc=$?
  if [ "$rc" -eq 2 ] && grep -q "safe-c add-on not installed" <<< "$out"; then pass "safe-c refuses without the add-on"
  else fail "safe-c refuses without the add-on" "exit $rc: $out"; fi
  mv "$root/libexec/safe-c.away" "$root/libexec/safe-c"
}

safe_c_verify_main() {
  local bundle addon work root moved t
  if [ "${1:-}" = --pinned ]; then
    [ $# -eq 2 ] || die "usage: $0 --pinned ADDON.tar.xz"
    addon="$2"
    bundle="$CACHE_DIR/safe-c/$(safe_c_build_bundle_asset "$HOST_OS" "$HOST_ARCH")"
    fetch_pinned "$(safe_c_build_bundle_url "$HOST_OS" "$HOST_ARCH")" \
      "$(safe_c_build_bundle_sha256 "$HOST_OS" "$HOST_ARCH")" "$bundle"
  else
    [ $# -eq 2 ] || die "usage: $0 BUNDLE.tar.xz ADDON.tar.xz | --pinned ADDON.tar.xz"
    bundle="$1" addon="$2"
    if [ -f "$bundle.sha256" ]; then
      [ "$(awk '{print $1}' "$bundle.sha256")" = "$(sha256_of "$bundle")" ] || die "checksum mismatch for $bundle"
    fi
  fi
  [ -f "$addon.sha256" ] || die "missing $addon.sha256"
  [ "$(awk '{print $1}' "$addon.sha256")" = "$(sha256_of "$addon")" ] || die "checksum mismatch for $addon"
  work="$(mktemp -d)"
  mkdir -p "$work/safe c"
  tar -C "$work/safe c" -xJf "$bundle"
  tar -C "$work/safe c" -xJf "$addon"
  root="$work/safe c/$TOOLCHAIN_NAME"
  READELF="$root/bin/llvm-readelf"; [ -x "$READELF" ] || unset READELF
  ALL_TARGETS="$(cd "$root/bin" && for t in *.cfg; do printf '%s ' "${t%.cfg}"; done)"
  [ -n "${ALL_TARGETS// /}" ] || die "no <triple>.cfg in the bundle"
  log "safe-c: $(basename "$addon") over $(basename "$bundle"); triples: $ALL_TARGETS"
  check_safe_c_binary "$root"
  for t in $ALL_TARGETS; do check_safe_c "$root" "$t"; done
  check_safe_c_refusals "$root"
  moved="$work/moved here/$TOOLCHAIN_NAME"
  mkdir -p "$work/moved here"
  mv "$root" "$moved"
  for t in $ALL_TARGETS; do check_safe_c "$moved" "$t" relocated; done
  rm -rf "$work"
  echo "safe-c verification: $VERIFY_FAILURES failure(s)"
  [ "$VERIFY_FAILURES" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
  export ROOT_DIR
  FIXTURES="$ROOT_DIR/tests/fixtures/safe-c"
  # shellcheck source=scripts/lib/env.sh
  source "$ROOT_DIR/scripts/lib/env.sh"
  # shellcheck source=scripts/verify/checks.sh
  source "$ROOT_DIR/scripts/verify/checks.sh"
  safe_c_verify_main "$@"
fi
