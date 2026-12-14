#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Verify a cosmo add-on archive over the bundle it pairs with (docs/cosmo.md, issue #81).
#
#   scripts/verify/cosmo.sh BUNDLE.tar.xz ADDON.tar.xz   bundle of the same version (its .sha256 is
#                                                        checked when present, e.g. a release build)
#   scripts/verify/cosmo.sh --pinned ADDON.tar.xz        the pinned COSMO_PAIR_BUNDLE for this host
#                                                        (fetched and checksum-verified)
#
# Both archives are extracted under a path without spaces (cosmocc rejects them). On the job's host:
# `cosmocc -mclang` and `cosmoc++ -mclang` compile and link tests/fixtures/cosmo/hello.{c,cpp} in
# one call into APEs that run and report clang, and whose x86_64 and aarch64 objects carry the
# bundle clang's exact version string; plain cosmocc/cosmoc++ (GCC) do the same and report gcc. A
# config-file canary proves the wrapper's --no-default-config (the bundle's clang alone picks the
# cfg up). Then the layout (wrapper, overlay, removals, licenses), the refusals (version skew, add-on
# missing, a path with a space) and the C/C++ checks again after moving the bundle elsewhere.
# Sourceable: check_cosmo ROOT [LABEL].

FIXTURES="${ROOT_DIR:-}/tests/fixtures/cosmo"

# cosmo_expect NAME OUTPUT WANT — pass when OUTPUT is exactly WANT.
cosmo_expect() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "want '$3', got: $(head -n 5 <<< "$2")"; fi
}

# check_cosmo ROOT [LABEL]
check_cosmo() {
  local root="$1" label="${2:+ ($2)}" tmp cv out fe lang cc mode f
  tmp="$(mktemp -d)"
  cv="$("$root/bin/clang" --version | head -n 1)"
  for mode in clang gcc; do
    for f in hello.c hello.cpp; do
      case "$f" in *.c) fe=cosmocc lang=C ;; *) fe=cosmoc++ lang=C++ ;; esac
      cc=(); if [ "$mode" = clang ]; then cc=(-mclang); fi
      if out="$("$root/bin/$fe" "${cc[@]}" -O2 -o "$tmp/$mode-$f" "$FIXTURES/$f" 2>&1)"; then
        out="$("$tmp/$mode-$f" 2>&1)" || out="exit $?: $out"
        cosmo_expect "cosmo $fe ${cc[*]:-(gcc)} runs$label" "$out" "hello from cosmo $lang ($mode)"
      else
        fail "cosmo $fe ${cc[*]:-(gcc)} builds$label" "$(tail -n 5 <<< "$out")"
      fi
    done
  done
  if grep -aqF "$cv" "$tmp/clang-hello.c.com.dbg" 2>/dev/null; then pass "cosmo -mclang uses the bundle's clang$label"
  else fail "cosmo -mclang uses the bundle's clang$label" "'$cv' not in hello.c.com.dbg"; fi
  # Separate compile: both architectures' objects come from the bundle's clang.
  if (cd "$tmp" && "$root/bin/cosmocc" -mclang -c "$FIXTURES/hello.c" -o obj.o >/dev/null 2>&1) &&
     grep -aqF "$cv" "$tmp/obj.o" && grep -aqF "$cv" "$tmp/.aarch64/obj.o"; then
    pass "cosmo -mclang -c x86_64 + aarch64 objects$label"
  else
    fail "cosmo -mclang -c x86_64 + aarch64 objects$label" "missing objects or '$cv'"
  fi
  rm -rf "$tmp"
}

# check_cosmo_config_canary ROOT — the wrapper ignores clang config files the bundle's clang loads.
check_cosmo_config_canary() {
  local root="$1" tmp c made=()
  tmp="$(mktemp -d)"
  printf '#ifdef COSMO_CFG_LEAK\n#error clang config file leaked into a cosmo compile\n#endif\nint f(void) { return 0; }\n' > "$tmp/leak.c"
  for c in x86_64.cfg aarch64.cfg clang.cfg; do
    if [ ! -e "$root/bin/$c" ]; then echo '-DCOSMO_CFG_LEAK' > "$root/bin/$c"; made+=("$root/bin/$c"); fi
  done
  if "$root/bin/clang" --target=x86_64 -fsyntax-only "$tmp/leak.c" >/dev/null 2>&1; then
    fail "cosmo config canary" "the bundle's clang did not load bin/x86_64.cfg; the canary proves nothing"
  else
    pass "cosmo config canary (the bundle's clang loads bin/x86_64.cfg)"
  fi
  if (cd "$tmp" && "$root/bin/cosmocc" -mclang -c leak.c -o leak.o) >/dev/null 2>&1; then
    pass "cosmo -mclang ignores clang config files (--no-default-config)"
  else
    fail "cosmo -mclang ignores clang config files" "a cfg reached libexec/cosmocc/libexec/clang"
  fi
  rm -f "${made[@]}"
  rm -rf "$tmp"
}

# check_cosmo_layout ROOT — wrapper, overlay, removals, licenses and metadata.
check_cosmo_layout() {
  local root="$1" c="$1/libexec/cosmocc" bad="" f
  grep -q -- '--no-default-config' "$c/libexec/clang" 2>/dev/null || bad="$bad libexec/clang-not-the-wrapper"
  for f in bin/x86_64-linux-cosmo-g++ bin/aarch64-linux-cosmo-g++ \
           libexec/gcc/x86_64-linux-cosmo/16.2.0/ld.bfd libexec/gcc/aarch64-linux-cosmo/16.2.0/ld.bfd \
           bin/mktemper bin/tlscc bin/apelink bin/fixupobj; do
    [ -x "$c/$f" ] || bad="$bad $f"
  done
  for f in bin/gmake bin/ctags bin/clang-format; do [ ! -e "$c/$f" ] || bad="$bad $f-shipped"; done
  grep -q 'LD_X86_64' "$c/bin/cosmocc" || bad="$bad bin/cosmocc-unpatched"
  for f in LICENSE.gpl2 LICENSE.gpl3 LICENSE.lgpl2 LICENSE.lgpl3 LICENSE.cosmopolitan; do
    [ -s "$root/share/cosmo/licenses/$f" ] || bad="$bad licenses/$f"
  done
  if [ -z "$bad" ]; then pass "cosmo layout"; else fail "cosmo layout" "$bad"; fi
}

# check_cosmo_refusals ROOT — exit 2 with a clear message on version skew, without the add-on and
# under a path with a space.
check_cosmo_refusals() {
  local root="$1" meta out rc parent spaced
  meta="$root/share/cosmo/cosmo.addon.json"
  cp "$meta" "$meta.orig"
  sed 's/^\( *"version": *"\)[^"]*/\11999.1.0/' "$meta.orig" > "$meta"
  out="$("$root/bin/cosmocc" -c "$FIXTURES/hello.c" -o /dev/null 2>&1)"; rc=$?
  if [ "$rc" -eq 2 ] && grep -q "1999.1.0" <<< "$out"; then pass "cosmo refuses another bundle version"
  else fail "cosmo refuses another bundle version" "exit $rc: $out"; fi
  mv "$meta.orig" "$meta"
  mv "$root/libexec/cosmocc" "$root/libexec/cosmocc.away"
  out="$("$root/bin/cosmoc++" -c "$FIXTURES/hello.cpp" -o /dev/null 2>&1)"; rc=$?
  if [ "$rc" -eq 2 ] && grep -q "cosmo add-on not installed" <<< "$out"; then pass "cosmo refuses without the add-on"
  else fail "cosmo refuses without the add-on" "exit $rc: $out"; fi
  mv "$root/libexec/cosmocc.away" "$root/libexec/cosmocc"
  parent="$(dirname "$root")"
  spaced="$parent/with space"
  mkdir -p "$spaced"
  mv "$root" "$spaced/"
  out="$("$spaced/${root##*/}/bin/cosmocc" -c "$FIXTURES/hello.c" -o /dev/null 2>&1)"; rc=$?
  if [ "$rc" -eq 2 ] && grep -q "path containing a space" <<< "$out"; then pass "cosmo refuses a path with a space"
  else fail "cosmo refuses a path with a space" "exit $rc: $out"; fi
  mv "$spaced/${root##*/}" "$parent/"
  rmdir "$spaced"
}

cosmo_verify_main() {
  local bundle addon work root moved
  if [ "${1:-}" = --pinned ]; then
    [ $# -eq 2 ] || die "usage: $0 --pinned ADDON.tar.xz"
    addon="$2"
    bundle="$CACHE_DIR/cosmo/$(cosmo_pair_bundle_asset "$HOST_OS" "$HOST_ARCH")"
    fetch_pinned "$(cosmo_pair_bundle_url "$HOST_OS" "$HOST_ARCH")" \
      "$(cosmo_pair_bundle_sha256 "$HOST_OS" "$HOST_ARCH")" "$bundle"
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
  case "$work" in *' '*) die "TMPDIR must not contain a space (cosmocc rejects it): $work" ;; esac
  mkdir -p "$work/cosmo"
  tar -C "$work/cosmo" -xJf "$bundle"
  tar -C "$work/cosmo" -xJf "$addon"
  root="$work/cosmo/$TOOLCHAIN_NAME"
  log "cosmo: $(basename "$addon") over $(basename "$bundle") on $HOST_OS-$HOST_ARCH"
  check_cosmo_layout "$root"
  check_cosmo "$root"
  check_cosmo_config_canary "$root"
  check_cosmo_refusals "$root"
  moved="$work/moved/$TOOLCHAIN_NAME"
  mkdir -p "$work/moved"
  mv "$root" "$moved"
  check_cosmo "$moved" relocated
  rm -rf "$work"
  echo "cosmo verification: $VERIFY_FAILURES failure(s)"
  [ "$VERIFY_FAILURES" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
  export ROOT_DIR
  FIXTURES="$ROOT_DIR/tests/fixtures/cosmo"
  # shellcheck source=scripts/lib/env.sh
  source "$ROOT_DIR/scripts/lib/env.sh"
  # shellcheck source=scripts/verify/checks.sh
  source "$ROOT_DIR/scripts/verify/checks.sh"
  cosmo_verify_main "$@"
fi
