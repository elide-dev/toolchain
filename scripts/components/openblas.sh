# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# OpenBLAS (static libopenblas.a with full CBLAS, LAPACK via C_LAPACK, and LAPACKE; BSD-3-Clause
# and netlib LAPACK BSD-3-Clause-Open-MPI). Uses C_LAPACK=ON + NOFORTRAN=1 so stage 50 builds
# BLAS+LAPACK with the bundle's C compiler alone, and sets CMAKE_CROSSCOMPILING=ON so OpenBLAS uses
# its built-in target tables instead of compiling and running host getarch under sanitizer flags.
build_openblas() {
  local t="$1" prefix="$2" tarball stage src arch_target cpu cmake_sys use_thread use_locking pc tmp_pc
  cpu="$(triple_cpu "$t")"
  case "$cpu" in
    aarch64|arm64) arch_target=ARMV8 ;;
    x86_64) arch_target=HASWELL ;;
    *) die "unsupported OpenBLAS target cpu for $t" ;;
  esac
  case "$(triple_os "$t")" in
    linux) cmake_sys=Linux ;;
    darwin) cmake_sys=Darwin ;;
    *) die "unsupported OpenBLAS target os for $t" ;;
  esac
  use_thread=1
  use_locking=0
  case "${SANITIZER_LAYER:-}" in
    # Assembly / inline-asm BLAS kernels write output buffers invisibly to MSan; use pure C KERNEL.generic.
    msan) arch_target=GENERIC ;;
    # OpenBLAS level3_thread.c coordinates worker threads via volatile flags and asm fences that TSan
    # cannot observe; serialize thread-safe callers via pthread mutexes under TSan.
    tsan) use_thread=0; use_locking=1 ;;
  esac
  tarball="$CACHE_DIR/components/OpenBLAS-$OPENBLAS_VERSION.tar.gz"
  fetch_pinned "$OPENBLAS_URL" "$OPENBLAS_SHA256" "$tarball"
  stage="$BUILD_DIR/components/$t/openblas/src"
  fresh_dir "$stage"
  tar -C "$stage" -xzf "$tarball"
  src="$stage/OpenBLAS-$OPENBLAS_VERSION"
  apply_patches openblas "$src"
  # Silence noisy pedantic warnings across ~7,000 f2c LAPACK files while keeping all target_cflags
  # (bitcode, hardening, sanitizers) intact via CMAKE_EXTRA_C_FLAGS.
  CMAKE_EXTRA_C_FLAGS="-w" cmake_target "$t" "$src" "$(component_build_dir openblas "$t")" "$prefix" \
    -DCMAKE_CROSSCOMPILING=ON \
    -DCMAKE_SYSTEM_NAME="$cmake_sys" \
    -DCMAKE_SYSTEM_PROCESSOR="$cpu" \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
    -DBUILD_TESTING=OFF -DBUILD_BENCHMARKS=OFF \
    -DNO_AFFINITY=1 -DUSE_OPENMP=0 -DUSE_THREAD="$use_thread" -DUSE_LOCKING="$use_locking" \
    -DNUM_THREADS=64 \
    -DDYNAMIC_ARCH=OFF -DTARGET="$arch_target" \
    -DC_LAPACK=ON -DNOFORTRAN=1
  # Upstream openblas.pc omits -lpthread -lm; append them because only static libopenblas.a ships
  # and glibc 2.17 consumers linking via pkg-config need libpthread and libm explicitly.
  pc="$prefix/lib/pkgconfig/openblas.pc"
  if [ -f "$pc" ] && ! grep -q -- '-lpthread' "$pc"; then
    tmp_pc="$pc.tmp"
    sed 's|^Libs:.*|& -lpthread -lm|' "$pc" > "$tmp_pc"
    mv "$tmp_pc" "$pc"
  fi
  if [ -z "${SANITIZER_LAYER:-}" ]; then
    fresh_dir "$BUNDLE_DIR/share/elide-toolchain/licenses/openblas"
    install -m 0644 "$src/LICENSE" "$BUNDLE_DIR/share/elide-toolchain/licenses/openblas/LICENSE"
    install -m 0644 "$src/lapack-netlib/LICENSE" \
      "$BUNDLE_DIR/share/elide-toolchain/licenses/openblas/LICENSE.lapack-netlib"
    install -m 0644 "$src/lapack-netlib/LAPACKE/LICENSE" \
      "$BUNDLE_DIR/share/elide-toolchain/licenses/openblas/LICENSE.lapacke"
    install -m 0644 "$src/GotoBLAS_00License.txt" \
      "$BUNDLE_DIR/share/elide-toolchain/licenses/openblas/GotoBLAS_00License.txt"
  fi
}
