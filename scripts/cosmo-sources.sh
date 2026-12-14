#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Write the cosmo add-on's corresponding-source archive (docs/cosmo.md, THIRD_PARTY.md):
#
#   scripts/cosmo-sources.sh [DIST_DIR]   -> DIST_DIR/<name>-<version>-cosmo-sources.tar.xz (+ .sha256)
#
# Every file of cosmo_sources (scripts/lib/cosmo.sh) is fetched and checked against its pinned
# SHA256, then stored unmodified under <name>-<version>-cosmo-sources/ with a SOURCES.md that names
# each file's origin, checksum and the binaries it corresponds to. Published once per release.
set -euo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
export ROOT_DIR
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"

cosmo_sources_main() {
  local dist="${1:-$DIST_DIR}" name dir f url sha archive work
  name="$(cosmo_sources_asset_name)"; name="${name%.tar.xz}"
  work="$(mktemp -d)"
  # shellcheck disable=SC2064 # expand $work now: it is local to this function
  trap "rm -rf '$work'" EXIT
  dir="$work/$name"
  mkdir -p "$dir" "$dist"
  {
    echo "# Corresponding sources of the cosmo add-on (elide-toolchain $TOOLCHAIN_VERSION)"
    echo
    echo "The cosmo add-on ships cosmocc $COSMOCC_VERSION with GCC 16.2, GNU binutils $COSMO_BINUTILS_VERSION and"
    echo "their statically linked GMP, MPFR, MPC and ISL taken from superconfigure $COSMO_SUPERCONFIGURE_TAG's"
    echo "x86_64-gcc.zip (sha256 $COSMO_GCC_X86_64_SHA256) and aarch64-gcc.zip"
    echo "(sha256 $COSMO_GCC_AARCH64_SHA256). superconfigure (tag $COSMO_SUPERCONFIGURE_TAG, commit"
    echo "$COSMO_SUPERCONFIGURE_REV) holds the build recipes and binutils patches; its GCC recipe clones"
    echo "jart/gcc branch portcosmo-16.2 without pinning a commit."
    echo
    echo "Binding (inferred from timing, not attested upstream): the GCC commit is the branch's only"
    echo "push ($COSMO_GCC_REV, 2026-12-10T15:51Z), shortly before the zips' GCC binaries were built;"
    echo "the binutils patch level is compiler/binutils/minimal.diff at the tag (its only later change"
    echo "was committed after the zips were published). See THIRD_PARTY.md."
    echo
    echo "| File | SHA-256 | Origin |"
    echo "|---|---|---|"
  } > "$dir/SOURCES.md"
  while read -r f url sha; do
    fetch_pinned "$url" "$sha" "$CACHE_DIR/cosmo-sources/$f"
    cp "$CACHE_DIR/cosmo-sources/$f" "$dir/$f"
    printf '| %s | %s | %s |\n' "$f" "$sha" "$url" >> "$dir/SOURCES.md"
  done < <(cosmo_sources)
  archive="$dist/$name.tar.xz"
  rm -f "$archive" "$archive.sha256"
  # The members are already compressed: store them with the fastest xz preset.
  COPYFILE_DISABLE=1 tar -C "$work" -cf - "$name" | xz -T0 -0 > "$archive.tmp"
  mv "$archive.tmp" "$archive"
  printf '%s  %s\n' "$(sha256_of "$archive")" "${archive##*/}" > "$archive.sha256"
  rm -rf "$work"
  log "wrote $archive"
}

cosmo_sources_main "$@"
