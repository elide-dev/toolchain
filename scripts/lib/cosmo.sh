# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# The Cosmopolitan add-on (docs/cosmo.md, issue #81): what the main build needs to know about it
# (its bundle paths for stage 90's excludes) and the pins, names and metadata stage 66 and
# scripts/verify/cosmo.sh use. The build itself is scripts/stages/66-cosmo.sh.

cosmo_enabled() { is_yes "${BUILD_COSMO:-no}"; }

cosmo_asset_name() {
  printf '%s-%s-%s-%s-cosmo.tar.xz\n' "$TOOLCHAIN_NAME" "$TOOLCHAIN_VERSION" "$HOST_OS" "$HOST_ARCH"
}

# cosmo_sources_asset_name — the corresponding-source archive, one per release (not per platform).
cosmo_sources_asset_name() { printf '%s-%s-cosmo-sources.tar.xz\n' "$TOOLCHAIN_NAME" "$TOOLCHAIN_VERSION"; }

# The released bundle the add-on is verified over outside a release (versions.env COSMO_PAIR_BUNDLE*).
cosmo_pair_bundle_asset() { printf '%s-%s-%s-%s.tar.xz\n' "$TOOLCHAIN_NAME" "$COSMO_PAIR_BUNDLE" "$1" "$2"; }
cosmo_pair_bundle_url() {
  printf 'https://github.com/elide-dev/toolchain/releases/download/v%s/%s\n' \
    "$COSMO_PAIR_BUNDLE" "$(cosmo_pair_bundle_asset "$1" "$2")"
}
cosmo_pair_bundle_sha256() { # OS ARCH — empty when no platform pin exists
  local v="COSMO_PAIR_BUNDLE_SHA256_${1^^}_${2^^}"
  printf '%s\n' "${!v:-}"
}

# cosmo_inputs — "FILE URL SHA256" per pinned binary input: cosmocc itself and the two
# superconfigure GCC/binutils zips laid over it, and Cosmopolitan's LICENSE.
cosmo_inputs() {
  local sc="https://cosmo.zip/pub/superconfigure/$COSMO_SUPERCONFIGURE_TAG"
  printf '%s %s %s\n' \
    "cosmocc-$COSMOCC_VERSION.zip" "$COSMOCC_URL" "$COSMOCC_SHA256" \
    "x86_64-gcc-$COSMO_SUPERCONFIGURE_TAG.zip" "$sc/x86_64-gcc.zip" "$COSMO_GCC_X86_64_SHA256" \
    "aarch64-gcc-$COSMO_SUPERCONFIGURE_TAG.zip" "$sc/aarch64-gcc.zip" "$COSMO_GCC_AARCH64_SHA256" \
    "cosmopolitan-LICENSE-$COSMOPOLITAN_REV" \
    "https://raw.githubusercontent.com/jart/cosmopolitan/$COSMOPOLITAN_REV/LICENSE" "$COSMO_LICENSE_SHA256"
}

# cosmo_sources — "FILE URL SHA256" per corresponding source of the GPL/LGPL binaries the add-on
# ships (THIRD_PARTY.md): superconfigure's recipes at the z0.0.70 tag, the GCC branch commit they
# clone, binutils and the GCC/binutils host libraries.
cosmo_sources() {
  local gnu=https://ftp.gnu.org/gnu
  printf '%s %s %s\n' \
    "superconfigure-$COSMO_SUPERCONFIGURE_REV.tar.gz" \
    "https://github.com/jart/superconfigure/archive/$COSMO_SUPERCONFIGURE_REV.tar.gz" "$COSMO_SRC_SUPERCONFIGURE_SHA256" \
    "gcc-$COSMO_GCC_REV.tar.gz" "https://github.com/jart/gcc/archive/$COSMO_GCC_REV.tar.gz" "$COSMO_SRC_GCC_SHA256" \
    "binutils-$COSMO_BINUTILS_VERSION.tar.gz" "$gnu/binutils/binutils-$COSMO_BINUTILS_VERSION.tar.gz" "$COSMO_SRC_BINUTILS_SHA256" \
    "gmp-$COSMO_GMP_VERSION.tar.xz" "$gnu/gmp/gmp-$COSMO_GMP_VERSION.tar.xz" "$COSMO_SRC_GMP_SHA256" \
    "mpfr-$COSMO_MPFR_VERSION.tar.xz" "$gnu/mpfr/mpfr-$COSMO_MPFR_VERSION.tar.xz" "$COSMO_SRC_MPFR_SHA256" \
    "mpc-$COSMO_MPC_VERSION.tar.gz" "$gnu/mpc/mpc-$COSMO_MPC_VERSION.tar.gz" "$COSMO_SRC_MPC_SHA256" \
    "isl-$COSMO_ISL_VERSION.tar.bz2" "https://gcc.gnu.org/pub/gcc/infrastructure/isl-$COSMO_ISL_VERSION.tar.bz2" "$COSMO_SRC_ISL_SHA256"
}

# cosmo_members_manifest — the committed `<path> <sha256>` manifest of the pinned cosmocc zip
# (COSMO_MEMBERS_MANIFEST overrides it for tests).
cosmo_members_manifest() { printf '%s\n' "${COSMO_MEMBERS_MANIFEST:-$ROOT_DIR/src/cosmo/cosmocc-$COSMOCC_VERSION.members.sha256}"; }

# cosmo_frontends — the front-end names under bin/, both copies of src/cosmo/cosmocc.
cosmo_frontends() { printf '%s\n' cosmocc cosmoc++; }

# cosmo_addon_paths — the add-on's bundle paths, relative to $OUT_DIR (disjoint from the main
# archive and the other add-ons).
cosmo_addon_paths() {
  local n="$TOOLCHAIN_NAME" f
  printf '%s\n' "$n/libexec/cosmocc" "$n/share/cosmo"
  while IFS= read -r f; do printf '%s/bin/%s\n' "$n" "$f"; done < <(cosmo_frontends)
}

# cosmo_addon_excludes — tar --exclude options keeping the add-on out of the main archive, even
# when an earlier BUILD_COSMO=yes run left it in the bundle directory.
cosmo_addon_excludes() {
  local p
  while IFS= read -r p; do printf -- '--exclude=%s\n' "$p"; done < <(cosmo_addon_paths)
}

install_cosmo_frontends() { # PREFIX
  local f
  mkdir -p "$1/bin"
  while IFS= read -r f; do
    rm -f "$1/bin/$f"
    install -m 0755 "$ROOT_DIR/src/cosmo/cosmocc" "$1/bin/$f"
  done < <(cosmo_frontends)
}

# cosmo_is_program FILE — status 0 for an APE (MZqFpD/jartsr), ELF or #! file: what must be
# executable under libexec/cosmocc/{bin,libexec} (cosmocc 5.1.0's zip stores many as 0644).
cosmo_is_program() {
  local m
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  m="$(head -c 6 "$1" 2>/dev/null | od -An -c | tr -d ' \n')"
  case "$m" in MZqFpD*|jartsr*|177ELF*|'#!'*) return 0 ;; *) return 1 ;; esac
}

# cosmo_addon_json — share/cosmo/cosmo.addon.json. One key per line: the POSIX sh front-end and
# the helper read "version" with sed; it is the bundle the add-on extracts over.
cosmo_addon_json() {
  local f u s sources=""
  while read -r f u s; do
    sources="$sources${sources:+,}
    {\"file\": \"$f\", \"url\": \"$u\", \"sha256\": \"$s\"}"
  done < <(cosmo_sources)
  cat <<EOF
{
  "name": "$TOOLCHAIN_NAME",
  "addon": "cosmo",
  "version": "$TOOLCHAIN_VERSION",
  "asset": "$(cosmo_asset_name)",
  "cosmoccVersion": "$COSMOCC_VERSION",
  "cosmoccSha256": "$COSMOCC_SHA256",
  "superconfigureTag": "$COSMO_SUPERCONFIGURE_TAG",
  "superconfigureRevision": "$COSMO_SUPERCONFIGURE_REV",
  "gccX86_64Sha256": "$COSMO_GCC_X86_64_SHA256",
  "gccAarch64Sha256": "$COSMO_GCC_AARCH64_SHA256",
  "clang": "bundle",
  "sourcesAsset": "$(cosmo_sources_asset_name)",
  "sources": [$sources
  ]
}
EOF
}
