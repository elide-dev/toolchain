# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Stage 90: finalize the bundle (front-ends, helper, metadata, relocatable sysroots, stripped
# tools) and write the archive, checksum and SBOM to $DIST_DIR.

stage_main() {
  local name archive meta="$BUNDLE_DIR/share/elide-toolchain" t
  install_frontends "$BUNDLE_DIR"
  install -m 0755 "$ROOT_DIR/src/elide-toolchain" "$BUNDLE_DIR/bin/elide-toolchain"
  install -m 0644 "$ROOT_DIR/rustversion" "$BUNDLE_DIR/rustversion"
  mkdir -p "$meta/licenses/toolchain" "$meta/licenses/llvm"
  install -m 0644 "$ROOT_DIR/LICENSE" "$ROOT_DIR/LICENSE-APACHE" "$ROOT_DIR/LICENSE-MIT" \
    "$ROOT_DIR/THIRD_PARTY.md" "$meta/licenses/toolchain/"
  install -m 0644 "$ROOT_DIR/llvm/llvm/LICENSE.TXT" "$meta/licenses/llvm/LICENSE.TXT"
  install -m 0644 "$ROOT_DIR/llvm/clang-tools-extra/LICENSE.TXT" "$meta/licenses/llvm/clang-tools-extra.txt"
  printf '%s\n' "$TOOLCHAIN_VERSION" > "$meta/VERSION"
  for t in $ALL_TARGETS; do relocate_prefix "$t"; done
  SANITIZER_MANIFEST="$(sanitizer_manifest_json)" ENABLED_COMPONENTS="$(enabled_components | xargs)" \
    BUILD_PROPELLER="${BUILD_PROPELLER:-yes}" BUILD_FLANG="${BUILD_FLANG:-no}" \
    LLVM_DEDUBB="${LLVM_DEDUBB:-yes}" MUSL_USE_MIMALLOC="${MUSL_USE_MIMALLOC:-yes}" \
    python3 "$ROOT_DIR/scripts/gen-manifest.py" manifest > "$meta/manifest.json"
  ENABLED_COMPONENTS="$(enabled_components | xargs)" BUILD_FLANG="${BUILD_FLANG:-no}" \
    python3 "$ROOT_DIR/scripts/gen-manifest.py" sbom > "$meta/sbom.cdx.json"
  relocate_bundle_cmake
  strip_tools

  name="$TOOLCHAIN_NAME-$TOOLCHAIN_VERSION-$HOST_OS-$HOST_ARCH"
  archive="$DIST_DIR/$name.tar.xz"
  mkdir -p "$DIST_DIR"
  rm -f "$archive" "$archive.sha256"
  # Compress explicitly (macOS bsdtar ignores XZ_OPT) and keep xattrs/AppleDouble files out on
  # darwin, so both OSes produce the same kind of archive.
  local tar_flags=()
  if [ "$HOST_OS" = darwin ]; then tar_flags=(--no-xattrs --no-mac-metadata); fi
  # Sanitizer add-on paths go into their own archives (scripts/lib/sanitizers.sh), never the main one.
  mapfile -t -O "${#tar_flags[@]}" tar_flags < <(addon_excludes)
  # So do the Safe C add-on's (stage 65 packages them itself; docs/safe-c.md).
  mapfile -t -O "${#tar_flags[@]}" tar_flags < <(safe_c_addon_excludes)
  # And the cosmo add-on's (stage 66; docs/cosmo.md).
  mapfile -t -O "${#tar_flags[@]}" tar_flags < <(cosmo_addon_excludes)
  local level
  level="$(xz_level)"
  log "compressing with xz -$level ($(is_release_build && echo release || echo non-release) build)"
  COPYFILE_DISABLE=1 tar -C "$OUT_DIR" "${tar_flags[@]}" -cf - "$TOOLCHAIN_NAME" | xz -T0 "-$level" > "$archive.tmp"
  mv "$archive.tmp" "$archive"
  printf '%s  %s\n' "$(sha256_of "$archive")" "$name.tar.xz" > "$archive.sha256"
  cp "$meta/sbom.cdx.json" "$DIST_DIR/$name.sbom.cdx.json"
  log "wrote $archive"
  package_sanitizer_addons
  # Inspect exact shipped archives after stripping, including every sanitizer add-on.
  local coverage_archives=("$archive") s
  for s in $(all_variants); do coverage_archives+=("$DIST_DIR/$(addon_asset_name "$s")"); done
  BUNDLE_DIR="$BUNDLE_DIR" TOOLCHAIN_VERSION="$TOOLCHAIN_VERSION" HOST_OS="$HOST_OS" HOST_ARCH="$HOST_ARCH" \
    python3 "$ROOT_DIR/scripts/symbol-coverage.py" "${coverage_archives[@]}"
}

# relocate_prefix TRIPLE — make a sysroot's metadata location-independent: .pc files use
# prefix=/usr (Linux, with PKG_CONFIG_SYSROOT_DIR) or ${pcfiledir} (macOS overlay); CMake
# package files use CMAKE_CURRENT_LIST_DIR; libtool .la files are removed.
relocate_prefix() {
  local t="$1" sysroot usr stage1_usr f up
  sysroot="$(sysroot_of "$t")"
  usr="$sysroot/usr"
  stage1_usr="$STAGE1_DIR/sysroot/$t/usr"
  find "$sysroot" -name '*.la' -delete
  while IFS= read -r f; do
    if [ "$(triple_os "$t")" = linux ]; then
      sed -i.bak -e "s#$usr#/usr#g" -e "s#$stage1_usr#/usr#g" "$f"
    else
      sed -i.bak -e "s#$usr#\${pcfiledir}/../..#g" "$f"
    fi
    rm -f "$f.bak"
  done < <(find "$sysroot" -name '*.pc')
  while IFS= read -r f; do
    up="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[2], os.path.dirname(sys.argv[1])))' "$f" "$usr")"
    sed -i.bak -e "s#$usr#\${CMAKE_CURRENT_LIST_DIR}/$up#g" -e "s#$stage1_usr#\${CMAKE_CURRENT_LIST_DIR}/$up#g" "$f"
    rm -f "$f.bak"
  done < <(grep -rlF -e "$usr" -e "$stage1_usr" --include='*.cmake' "$sysroot" || true)
  return 0
}

# relocate_bundle_cmake — LLVM's installed CMake package files embed build-tree paths. Paths under
# the bundle become ${CMAKE_CURRENT_LIST_DIR}-relative; any other build path is blanked.
# musl's musl-clang/ld.musl-clang wrapper scripts hard-code the stage1 compiler and are unused: removed.
relocate_bundle_cmake() {
  local f up t
  for t in $ALL_TARGETS; do
    rm -f "$(sysroot_of "$t")/usr/bin/musl-clang" "$(sysroot_of "$t")/usr/bin/ld.musl-clang"
  done
  [ -d "$BUNDLE_DIR/lib/cmake" ] || return 0
  while IFS= read -r f; do
    up="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[2], os.path.dirname(sys.argv[1])))' "$f" "$BUNDLE_DIR")"
    python3 - "$f" "$BUNDLE_DIR" "$up" "$OUT_DIR" "$ROOT_DIR" <<'PY'
import re, sys
f, bundle, up, out, root = sys.argv[1:]
s = open(f).read()
s = s.replace(bundle, "${CMAKE_CURRENT_LIST_DIR}/" + up)
# remaining build paths: blank quoted values, then unquoted ones
for base in (out, root):
    s = re.sub(r'"%s[^"\n]*"' % re.escape(base), '""', s)
    s = re.sub(r'(?<=[ (])%s[^\s)"]*' % re.escape(base), '""', s)
open(f, "w").write(s)
PY
  done < <(grep -rlF -e "$BUNDLE_DIR" -e "$OUT_DIR" -e "$ROOT_DIR" "$BUNDLE_DIR/lib/cmake" || true)
  return 0
}

strip_tools() {
  local symbols="$DIST_DIR/$TOOLCHAIN_NAME-$TOOLCHAIN_VERSION-$HOST_OS-$HOST_ARCH-symbols"
  mkdir -p "$symbols"
  env LLVM_BIN="$BUNDLE_DIR/bin" BUNDLE_DIR="$BUNDLE_DIR" SYMBOLS_DIR="$symbols" \
    python3 "$ROOT_DIR/scripts/preserve-symbols.py"
  return 0
}
