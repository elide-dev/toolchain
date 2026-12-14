# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# The Safe C / Safe C++ add-on (docs/safe-c.md, issue #82): what the main build needs to know about
# it (the optional submodule, the add-on's bundle paths for stage 90's excludes) and the names and
# metadata stage 65 writes. The build itself is scripts/stages/65-safe-c.sh.

safe_c_enabled() { is_yes "${BUILD_SAFE_C:-no}"; }

# submodule_optional PATH — status 0 for a submodule the current build neither needs nor checks out:
# safe-c unless BUILD_SAFE_C=yes (its .gitmodules entry has update = none).
submodule_optional() { [ "$1" = safe-c ] && ! safe_c_enabled; }

# The released bundle stage 65 compiles with (versions.env SAFE_C_BUILD_BUNDLE*).
safe_c_build_bundle_asset() { printf '%s-%s-%s-%s.tar.xz\n' "$TOOLCHAIN_NAME" "$SAFE_C_BUILD_BUNDLE" "$1" "$2"; }
safe_c_build_bundle_url() {
  printf 'https://github.com/elide-dev/toolchain/releases/download/v%s/%s\n' \
    "$SAFE_C_BUILD_BUNDLE" "$(safe_c_build_bundle_asset "$1" "$2")"
}
safe_c_build_bundle_sha256() { # OS ARCH — empty when no platform pin exists
  local v="SAFE_C_BUILD_BUNDLE_SHA256_${1^^}_${2^^}"
  printf '%s\n' "${!v:-}"
}

# safe_c_cf_unmarked_allowed BUILD_BUNDLE — status 0 when that build bundle is listed in
# SAFE_C_CF_UNMARKED_BUNDLES (versions.env): released before its runtimes carried CET/BTI property
# notes, so an add-on built with it may lack the note. Any other bundle must produce the note.
safe_c_cf_unmarked_allowed() {
  local b
  for b in ${SAFE_C_CF_UNMARKED_BUNDLES:-}; do [ "$b" = "$1" ] && return 0; done
  return 1
}

# safe_c_llvm_major SAFE_C_SRC — the fork's LLVM major (its resource directory lib/clang/<major>),
# from cmake/Modules/LLVMVersion.cmake; not the main build's LLVM_MAJOR.
safe_c_llvm_major() {
  local f="$1/cmake/Modules/LLVMVersion.cmake" m
  [ -f "$f" ] || die "safe-c has no cmake/Modules/LLVMVersion.cmake"
  m="$(sed -n 's/^[[:space:]]*set(LLVM_VERSION_MAJOR[[:space:]][[:space:]]*\([0-9][0-9]*\)[[:space:]]*).*/\1/p' "$f" | head -n 1)"
  [ -n "$m" ] || die "no LLVM_VERSION_MAJOR in $f"
  printf '%s\n' "$m"
}

safe_c_asset_name() {
  printf '%s-%s-%s-%s-safe-c.tar.xz\n' "$TOOLCHAIN_NAME" "$TOOLCHAIN_VERSION" "$HOST_OS" "$HOST_ARCH"
}

# safe_c_default_triple — what the unprefixed safecc/safec++ check for: the gnu triple on Linux,
# the bundle's only triple on darwin.
safe_c_default_triple() {
  local t
  t="$(bundle_triple_for_libc gnu)" || t="${ALL_TARGETS%% *}"
  printf '%s\n' "$t"
}

# safe_c_frontends — the front-end names under bin/, all copies of src/safe-c/safecc.
safe_c_frontends() {
  local t
  for t in $ALL_TARGETS; do printf '%s\n' "$t-safecc" "$t-safec++"; done
  printf '%s\n' safecc safec++
}

# safe_c_addon_paths — the add-on's bundle paths, relative to $OUT_DIR (disjoint from the main
# archive and from the sanitizer add-ons).
safe_c_addon_paths() {
  local n="$TOOLCHAIN_NAME" f
  printf '%s\n' "$n/libexec/safe-c" "$n/share/safe-c"
  while IFS= read -r f; do printf '%s/bin/%s\n' "$n" "$f"; done < <(safe_c_frontends)
}

# safe_c_addon_excludes — tar --exclude options keeping the add-on out of the main archive, even
# when an earlier BUILD_SAFE_C=yes run left it in the bundle directory.
safe_c_addon_excludes() {
  local p
  while IFS= read -r p; do printf -- '--exclude=%s\n' "$p"; done < <(safe_c_addon_paths)
}

install_safe_c_frontends() { # PREFIX
  local f
  mkdir -p "$1/bin"
  while IFS= read -r f; do
    rm -f "$1/bin/$f"
    install -m 0755 "$ROOT_DIR/src/safe-c/safecc" "$1/bin/$f"
  done < <(safe_c_frontends)
}

# safe_c_addon_json CF_MARKERS — share/safe-c/safe-c.addon.json. One key per line: the POSIX sh
# front-end and helper read it with sed. "version" is the bundle the add-on extracts over (the
# front-end refuses any other); CF_MARKERS is "required" when the build bundle links CET/BTI-marked
# binaries (stage 65 probes it), else "unavailable".
safe_c_addon_json() {
  local t triples=""
  for t in $ALL_TARGETS; do triples="$triples${triples:+, }\"$t\""; done
  cat <<EOF
{
  "name": "$TOOLCHAIN_NAME",
  "addon": "safe-c",
  "version": "$TOOLCHAIN_VERSION",
  "asset": "$(safe_c_asset_name)",
  "defaultTriple": "$(safe_c_default_triple)",
  "triples": [$triples],
  "source": "https://github.com/elide-tools/safe-c",
  "branch": "$SAFE_C_REF",
  "revision": "$SAFE_C_REV",
  "safeCVersion": "$SAFE_C_VERSION",
  "buildBundle": "$SAFE_C_BUILD_BUNDLE",
  "cfMarkers": "$1"
}
EOF
}
