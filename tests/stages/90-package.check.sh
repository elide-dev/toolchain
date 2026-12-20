#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"
name="$TOOLCHAIN_NAME-$TOOLCHAIN_VERSION-$HOST_OS-$HOST_ARCH"
a="$DIST_DIR/$name.tar.xz"
assert_file "$a"
assert_file "$a.sha256"
assert_file "$DIST_DIR/$name.sbom.cdx.json"
assert_eq "$(awk '{print $1}' "$a.sha256")" "$(sha256_of "$a")" "checksum matches"
assert_eq "$(awk '{print $2}' "$a.sha256")" "$name.tar.xz" "checksum names the file"
listing="$(tar -tJf "$a")"
assert_eq "$(printf '%s\n' "$listing" | cut -d/ -f1 | sort -u)" "$TOOLCHAIN_NAME" "single top-level dir"
for f in share/elide-toolchain/licenses/toolchain/LICENSE share/elide-toolchain/licenses/toolchain/LICENSE-APACHE share/elide-toolchain/licenses/toolchain/LICENSE-MIT share/elide-toolchain/licenses/toolchain/THIRD_PARTY.md share/elide-toolchain/licenses/llvm/LICENSE.TXT share/elide-toolchain/licenses/llvm/clang-tools-extra.txt share/elide-toolchain/licenses/rust/rustc/COPYRIGHT share/elide-toolchain/licenses/rust/cargo/LICENSE-THIRD-PARTY share/elide-toolchain/licenses/bmake/LICENSE share/elide-toolchain/licenses/bmake/NOTICE.mk share/elide-toolchain/licenses/ninja/COPYING share/elide-toolchain/licenses/ninja/LICENSE.rapidhash share/elide-toolchain/licenses/ninja/LICENSE.emhash share/elide-toolchain/licenses/pkgconf/COPYING share/elide-toolchain/licenses/pkgconf/LICENSE.getopt_long rustversion rust/bin/rustc rust/bin/cargo bin/clangd bin/bmake bin/ninja bin/pkgconf share/mk/sys.mk bin/elide-toolchain share/elide-toolchain/manifest.json share/elide-toolchain/VERSION share/elide-toolchain/sbom.cdx.json; do
  assert_contains "$listing" "$TOOLCHAIN_NAME/$f"
done
if component_enabled libjpeg-turbo; then
  assert_contains "$listing" "$TOOLCHAIN_NAME/share/elide-toolchain/licenses/libjpeg-turbo/LICENSE.md"
  assert_contains "$listing" "$TOOLCHAIN_NAME/share/elide-toolchain/licenses/libjpeg-turbo/README.ijg"
fi
if component_enabled openblas; then
  assert_contains "$listing" "$TOOLCHAIN_NAME/share/elide-toolchain/licenses/openblas/LICENSE"
  assert_contains "$listing" "$TOOLCHAIN_NAME/share/elide-toolchain/licenses/openblas/LICENSE.lapack-netlib"
  assert_contains "$listing" "$TOOLCHAIN_NAME/share/elide-toolchain/licenses/openblas/LICENSE.lapacke"
  assert_contains "$listing" "$TOOLCHAIN_NAME/share/elide-toolchain/licenses/openblas/GotoBLAS_00License.txt"
fi
if is_yes "${BUILD_FLANG:-no}"; then
  if [ "$HOST_OS" = linux ]; then
    flang_t="$(bundle_triple_for_libc gnu)"
    flang_rt_sub="$flang_t"
  else
    flang_t="$ALL_TARGETS"
    flang_rt_sub="darwin"
  fi
  assert_ok grep -Fxq "$TOOLCHAIN_NAME/bin/flang" <<< "$listing"
  assert_contains "$listing" "$TOOLCHAIN_NAME/bin/flang-$LLVM_MAJOR"
  assert_contains "$listing" "$TOOLCHAIN_NAME/bin/flang-new"
  assert_contains "$listing" "$TOOLCHAIN_NAME/bin/$flang_t-flang.cfg"
  assert_contains "$listing" "$TOOLCHAIN_NAME/include/flang/iso_c_binding.mod"
  assert_contains "$listing" "$TOOLCHAIN_NAME/lib/clang/$LLVM_MAJOR/lib/$flang_rt_sub/libflang_rt.runtime.a"
  assert_contains "$listing" "$TOOLCHAIN_NAME/share/elide-toolchain/licenses/llvm/flang.txt"
fi
assert_eq "$(tar -xJOf "$a" "$TOOLCHAIN_NAME/rustversion")" "$(cat "$ROOT_DIR/rustversion")" "packaged Rust toolchain pin matches"
assert_contains "$listing" "$TOOLCHAIN_NAME/bin/wasm-ld"
for t in $WASM_TARGETS; do
  assert_contains "$listing" "$TOOLCHAIN_NAME/lib/clang/$LLVM_MAJOR/lib/$t/libclang_rt.builtins.a"
done
for t in $ALL_TARGETS; do
  assert_contains "$listing" "$TOOLCHAIN_NAME/bin/$t.cfg"
  assert_contains "$listing" "$TOOLCHAIN_NAME/share/elide-toolchain/cmake/$t.cmake"
  leaks="$(grep -rlF "$BUNDLE_DIR" --include='*.pc' --include='*.cmake' "$(sysroot_of "$t")" || true)"
  assert_eq "$leaks" "" "no build paths in $t .pc/.cmake files"
  assert_eq "$(find "$(sysroot_of "$t")" -name '*.la' | head -1)" "" "no libtool archives"
done
# Sanitizer add-ons (BUILD_SANITIZER_VARIANTS=yes): one archive per variant, single root, disjoint
# from the main archive; the main archive carries none of their paths.
for s in $(all_variants); do
  ad="$DIST_DIR/$(addon_asset_name "$s")"
  assert_file "$ad"
  assert_eq "$(awk '{print $1}' "$ad.sha256")" "$(sha256_of "$ad")" "$s add-on checksum matches"
  al="$(tar -tJf "$ad")"
  assert_eq "$(printf '%s\n' "$al" | cut -d/ -f1 | sort -u)" "$TOOLCHAIN_NAME" "$s add-on: single top-level dir"
  assert_contains "$al" "$TOOLCHAIN_NAME/$(addon_json_rel "$s")"
  assert_eq "$(comm -12 <(printf '%s\n' "$listing" | sed 's#/$##' | sort -u) <(printf '%s\n' "$al" | sed 's#/$##' | sort -u) | head -3)" "" "$s add-on disjoint from the main archive"
done
finish
