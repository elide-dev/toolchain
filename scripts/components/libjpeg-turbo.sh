# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# libjpeg-turbo (static libjpeg v6.2 API library, headers, pkg-config).
# On aarch64/arm64, Neon SIMD is pure Clang C intrinsics (carries bitcode and BTI, needs no nasm)
# and is enabled except under MSan; x86_64 uses WITH_SIMD=OFF to avoid requiring nasm on build hosts.
build_libjpeg_turbo() {
  local t="$1" prefix="$2" tarball stage src simd=OFF
  case "$(triple_cpu "$t")" in
    aarch64|arm64) if [ "${SANITIZER_LAYER:-}" != msan ]; then simd=ON; fi ;;
  esac
  tarball="$CACHE_DIR/components/libjpeg-turbo-$LIBJPEG_TURBO_VERSION.tar.gz"
  fetch_pinned "$LIBJPEG_TURBO_URL" "$LIBJPEG_TURBO_SHA256" "$tarball"
  stage="$BUILD_DIR/components/$t/libjpeg-turbo/src"
  fresh_dir "$stage"
  tar -C "$stage" -xzf "$tarball"
  src="$stage/libjpeg-turbo-$LIBJPEG_TURBO_VERSION"
  apply_patches libjpeg-turbo "$src"
  cmake_target "$t" "$src" "$(component_build_dir libjpeg-turbo "$t")" "$prefix" \
    -DENABLE_SHARED=OFF -DENABLE_STATIC=ON \
    -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF -DWITH_SIMD="$simd"
  rm -rf "$prefix/share/doc/libjpeg-turbo"
  rmdir "$prefix/share/doc" 2>/dev/null || true
  if [ -z "${SANITIZER_LAYER:-}" ]; then
    fresh_dir "$BUNDLE_DIR/share/elide-toolchain/licenses/libjpeg-turbo"
    install -m 0644 "$src/LICENSE.md" "$BUNDLE_DIR/share/elide-toolchain/licenses/libjpeg-turbo/LICENSE.md"
    install -m 0644 "$src/README.ijg" "$BUNDLE_DIR/share/elide-toolchain/licenses/libjpeg-turbo/README.ijg"
  fi
}
