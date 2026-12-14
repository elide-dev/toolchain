# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Stage 66: the Cosmopolitan add-on (docs/cosmo.md, issue #81). Off unless BUILD_COSMO=yes.
# Repackages the pinned cosmocc 5.1.0 zip with no compiler build: its GCC/binutils are replaced by
# superconfigure z0.0.70's x86_64-gcc.zip and aarch64-gcc.zip (pinned by cosmopolitan 5.1.0's own
# tool/cosmocc/package.sh), its GNU make, ctags and clang-format are dropped, its clang is replaced by a wrapper to
# the bundle's clang (src/cosmo/clang-wrapper), and src/patches/cosmocc is applied. The result goes
# under libexec/cosmocc with the bin/cosmocc and bin/cosmoc++ front-ends and share/cosmo (metadata,
# licenses), and $DIST_DIR/<name>-<ver>-<os>-<arch>-cosmo.tar.xz (+ .sha256) is written.
# Self-contained: it reads nothing the main stages build, so `BUILD_COSMO=yes ./build.sh --only
# 66-cosmo` works from a bare checkout. The corresponding sources are written by
# scripts/cosmo-sources.sh (a release asset of their own).

# The GCC/binutils paths of cosmocc the z0.0.70 overlay must replace (see cosmo_assemble_tree).
COSMO_OVERLAID='^(bin/[a-z0-9_]+-linux-cosmo-|[a-z0-9_]+-linux-cosmo/(bin|lib/ldscripts)/|libexec/gcc/|lib/gcc/.*\.(a|o|so)$)'

stage_applies() { cosmo_enabled; }

stage_main() {
  local b="$BUILD_DIR/cosmo" tree f url sha d="$BUNDLE_DIR/libexec/cosmocc" s="$BUNDLE_DIR/share/cosmo"
  require_cmd unzip
  fresh_dir "$b"
  tree="$b/cosmocc"
  mkdir -p "$tree"
  while read -r f url sha; do
    if [ "$f" = "cosmocc-$COSMOCC_VERSION.zip" ]; then
      # Upstream has replaced this asset in place (docs/cosmo.md): say how to see what changed.
      (fetch_pinned "$url" "$sha" "$CACHE_DIR/cosmo/$f") ||
        die "cosmocc-$COSMOCC_VERSION.zip no longer matches COSMOCC_SHA256. If upstream replaced it, download it and run: scripts/cosmo-members.py NEW.zip | diff $(cosmo_members_manifest) - (then re-pin per docs/cosmo.md)"
    else
      fetch_pinned "$url" "$sha" "$CACHE_DIR/cosmo/$f"
    fi
  done < <(cosmo_inputs)
  cosmo_assemble_tree "$tree" "$CACHE_DIR/cosmo"
  rm -rf "$d" "$s"
  mkdir -p "$(dirname "$d")" "$s/licenses"
  cp -pPR "$tree" "$d"
  for f in "$tree"/LICENSE*; do install -m 0644 "$f" "$s/licenses/${f##*/}"; done
  install -m 0644 "$CACHE_DIR/cosmo/cosmopolitan-LICENSE-$COSMOPOLITAN_REV" "$s/licenses/LICENSE.cosmopolitan"
  install -m 0644 "$tree/README.md" "$s/licenses/cosmocc-README.md"
  cosmo_addon_json > "$s/cosmo.addon.json"
  install_cosmo_frontends "$BUNDLE_DIR"
  package_cosmo_addon
}

# cosmo_assemble_tree DIR CACHE — cosmocc 5.1.0 with the overlay, removals, wrapper and patch.
cosmo_assemble_tree() {
  local tree="$1" cache="$2" kept f
  log "extracting cosmocc-$COSMOCC_VERSION.zip"
  # Info-ZIP warns that it cannot chmod symlinks on Linux; the link targets carry the modes.
  unzip -q "$cache/cosmocc-$COSMOCC_VERSION.zip" -d "$tree" 2> >(grep -v 'lchmod' >&2 || true)
  # Beyond the zip's sha256: every regular member matches the committed per-member manifest.
  python3 -I "$ROOT_DIR/scripts/cosmo-members.py" --check "$(cosmo_members_manifest)" "$tree" ||
    die "cosmocc-$COSMOCC_VERSION.zip members differ from $(cosmo_members_manifest)"
  # Every GCC/binutils file of cosmocc 5.1.0 must be replaced by the overlay (their sources are the
  # ones published); fail closed if upstream ships one the z0.0.70 zips do not. That covers the
  # <arch>-linux-cosmo-* drivers and binutils in bin/, GCC's libexec/gcc and lib/gcc archives and
  # objects, and binutils' <arch>-linux-cosmo/bin and lib/ldscripts tool dirs (5.1.0 ships none;
  # the rest of <arch>-linux-cosmo/lib is Cosmopolitan's own libc, libcxx and crt).
  kept="$(cd "$tree" && find bin libexec/gcc lib/gcc ./*-linux-cosmo \( -type f -o -type l \) 2>/dev/null |
            sed 's#^\./##' | { grep -E "$COSMO_OVERLAID" || true; } | LC_ALL=C sort)"
  for f in x86_64 aarch64; do
    log "overlaying superconfigure $COSMO_SUPERCONFIGURE_TAG $f-gcc.zip"
    unzip -q -o "$cache/$f-gcc-$COSMO_SUPERCONFIGURE_TAG.zip" -d "$tree"
    kept="$(LC_ALL=C comm -23 <(printf '%s\n' "$kept") \
              <(unzip -Z1 "$cache/$f-gcc-$COSMO_SUPERCONFIGURE_TAG.zip" | LC_ALL=C sort))"
  done
  [ -z "${kept//[[:space:]]/}" ] || die "cosmocc ships GCC/binutils files the overlay does not replace: $(xargs <<< "$kept")"
  # As cosmopolitan's tool/cosmocc/package.sh trims the same zips.
  rm -f "$tree"/bin/*-cpp "$tree"/bin/*-gcc-* "$tree"/bin/*-gprof "$tree"/bin/*-strings
  # GNU make and ctags (GPL, built from the cosmopolitan tree) and clang-format (from superconfigure's
  # LLVM, which is not redistributed; the bundle has its own) are not part of the add-on.
  rm -f "$tree/bin/gmake" "$tree/bin/ctags" "$tree/bin/clang-format"
  rm -f "$tree/libexec/clang"
  install -m 0755 "$ROOT_DIR/src/cosmo/clang-wrapper" "$tree/libexec/clang"
  apply_patches cosmocc "$tree"
  while IFS= read -r -d '' f; do
    if cosmo_is_program "$f"; then chmod 0755 "$f"; fi
  done < <(find "$tree/bin" "$tree/libexec" -type f -print0)
  [ -x "$tree/libexec/gcc/x86_64-linux-cosmo/16.2.0/ld.bfd" ] || die "no ld.bfd after the overlay"
  [ -x "$tree/bin/x86_64-linux-cosmo-g++" ] || die "no x86_64-linux-cosmo-g++ after the overlay"
  grep -q 'LD_X86_64' "$tree/bin/cosmocc" || die "src/patches/cosmocc did not apply"
}

# package_cosmo_addon — $DIST_DIR/<asset> (+ .sha256) holding only cosmo_addon_paths.
package_cosmo_addon() {
  local base p paths=() archive level tar_flags=()
  base="$(dirname "$BUNDLE_DIR")"
  while IFS= read -r p; do
    [ -e "$base/$p" ] || die "cosmo add-on: missing $p (run 66-cosmo)"
    paths+=("$p")
  done < <(cosmo_addon_paths)
  level="$(xz_level)"
  if [ "$HOST_OS" = darwin ]; then tar_flags=(--no-xattrs --no-mac-metadata); fi
  archive="$DIST_DIR/$(cosmo_asset_name)"
  mkdir -p "$DIST_DIR"
  rm -f "$archive" "$archive.sha256"
  COPYFILE_DISABLE=1 tar -C "$base" "${tar_flags[@]}" -cf - "${paths[@]}" | xz -T0 "-$level" > "$archive.tmp"
  mv "$archive.tmp" "$archive"
  printf '%s  %s\n' "$(sha256_of "$archive")" "${archive##*/}" > "$archive.sha256"
  log "wrote $archive"
}
