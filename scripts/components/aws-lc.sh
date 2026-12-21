# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# AWS-LC (libcrypto/libssl). Static (PIC) everywhere; shared libraries as well on Linux (not in
# sanitizer add-on builds, which are static-only: SANITIZER_LAYER, stage 60).
build_aws_lc() {
  local t="$1" prefix="$2" src shared variant=()
  local common=(-DBUILD_LIBSSL=ON -DBUILD_TOOL=OFF -DBUILD_TESTING=OFF -DDISABLE_GO=ON -DDISABLE_PERL=ON)
  read -r -a variant <<< "$(component_variant_args aws-lc)"
  src="$(stage_source aws-lc "$t")"
  cmake_target "$t" "$src" "$(component_build_dir aws-lc "$t")" "$prefix" "${common[@]}" "${variant[@]}" \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON
  if [ "$(triple_os "$t")" = linux ] && [ -z "${SANITIZER_LAYER:-}" ]; then
    shared="$BUILD_DIR/components/$t/aws-lc/build-shared"
    fresh_dir "$shared"
    cmake_target "$t" "$src" "$shared" "$prefix" "${common[@]}" -DBUILD_SHARED_LIBS=ON
  fi
  # Consumers can generate bindings per target with their own bindgen and libclang.
  local dest="$prefix/share/aws-lc-rust"
  mkdir -p "$dest"
  install -m 0644 "$ROOT_DIR/src/aws-lc-rust/CMakeLists.txt" "$src/LICENSE" \
    "$src/cmake/rust_bindings.cmake" "$src/cmake/rust_wrapper.h.in" "$dest/"
}
