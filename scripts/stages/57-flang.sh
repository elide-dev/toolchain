# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Stage 57 (opt-in via BUILD_FLANG=yes): build LLVM Flang (`bin/flang-<major>`, symlinks `flang`,
# `flang-new`, `<triple>-flang`, and `bin/<triple>-flang.cfg`), its flattened intrinsic Fortran
# `.mod` files (`include/flang/*.mod`), and the static `flang-rt` runtime archive
# (`lib/clang/<major>/lib/<subdir>/libflang_rt.runtime.a`) from the pinned `llvm` submodule.
#
# Built in its own build tree so it can set `-DLLVM_ENABLE_EH=OFF` (required by LLVM 23 flang)
# without conflicting with stage 40's `-DLLVM_ENABLE_EH=ON`, and installs only Flang's own binary,
# config, modules, and runtime archive without overwriting stage-10/stage-40 Clang/LLVM files.

stage_applies() { is_yes "${BUILD_FLANG:-no}"; }

stage_main() {
  local t rt_subdir
  if [ "$HOST_OS" = linux ]; then
    t="$(bundle_triple_for_libc gnu)"
    rt_subdir="$t"
  else
    t="$ALL_TARGETS"
    rt_subdir="darwin"
  fi
  [ -x "$BUNDLE_DIR/bin/$t-clang" ] || die "bundled host compiler missing ($BUNDLE_DIR/bin/$t-clang)"

  apply_patches llvm "$ROOT_DIR/llvm"
  build_flang_driver "$t"
  build_flang_rt "$t" "$rt_subdir"

  mkdir -p "$BUNDLE_DIR/share/elide-toolchain/licenses/llvm"
  install -m 0644 "$ROOT_DIR/llvm/flang/LICENSE.TXT" \
    "$BUNDLE_DIR/share/elide-toolchain/licenses/llvm/flang.txt"
}

build_flang_driver() {
  local t="$1" b="$BUILD_DIR/flang/driver" af deps="$OUT_DIR/llvm-deps" bin
  local launcher=() cmake_args=()
  af="$(arch_flags "$t")"
  mapfile -t launcher < <(llvm_cache_args; llvm_link_jobs_args)
  fresh_dir "$b"
  cmake_args=(
    -S "$ROOT_DIR/llvm/llvm" -B "$b" -G Ninja "${launcher[@]}"
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_C_FLAGS_RELEASE="-O3 -DNDEBUG -g"
    -DCMAKE_CXX_FLAGS_RELEASE="-O3 -DNDEBUG -g"
    -DCMAKE_C_COMPILER="$BUNDLE_DIR/bin/$t-clang"
    -DCMAKE_CXX_COMPILER="$BUNDLE_DIR/bin/$t-clang++"
    -DCMAKE_ASM_COMPILER="$BUNDLE_DIR/bin/$t-clang"
    -DCMAKE_AR="$BUNDLE_DIR/bin/llvm-ar"
    -DCMAKE_RANLIB="$BUNDLE_DIR/bin/llvm-ranlib"
    -DCMAKE_NM="$BUNDLE_DIR/bin/llvm-nm"
    -DCMAKE_C_FLAGS="$af"
    -DCMAKE_CXX_FLAGS="$af"
    -DLLVM_ENABLE_PROJECTS="mlir;clang;flang"
    -DFLANG_ENABLE_FLANG_RT=OFF
    -DLLVM_TARGETS_TO_BUILD="$LLVM_TARGETS"
    -DLLVM_DEFAULT_TARGET_TRIPLE="$t"
    -DLLVM_BUILD_LLVM_DYLIB=OFF
    -DLLVM_LINK_LLVM_DYLIB=OFF
    -DCLANG_LINK_CLANG_DYLIB=OFF
    -DCLANG_TOOL_CLANG_SHLIB_BUILD=OFF
    -DLLVM_ENABLE_EH=OFF
    -DLLVM_ENABLE_RTTI=OFF
    -DLLVM_ENABLE_LIBXML2=OFF
    -DLLVM_ENABLE_LIBEDIT=OFF
    -DLLVM_ENABLE_LIBPFM=OFF
    -DLLVM_ENABLE_CURL=OFF
    -DLLVM_ENABLE_HTTPLIB=OFF
    -DLLVM_ENABLE_FFI=OFF
    -DLLVM_INCLUDE_TESTS=OFF
    -DLLVM_INCLUDE_BENCHMARKS=OFF
    -DLLVM_INCLUDE_EXAMPLES=OFF
    -DLLVM_INCLUDE_DOCS=OFF
    -DCLANG_INCLUDE_TESTS=OFF
    -DCLANG_TOOL_C_INDEX_TEST_BUILD=OFF
    -DFLANG_INCLUDE_TESTS=OFF
    -DMLIR_INCLUDE_TESTS=OFF
    -DLLVM_FORCE_VC_REPOSITORY=https://github.com/llvm/llvm-project.git
  )
  if [ "$HOST_OS" = linux ]; then
    [ -f "$deps/lib/libzstd.a" ] || die "llvm deps missing; run 36-llvm-deps"
    cmake_args+=(
      -DCMAKE_EXE_LINKER_FLAGS="-Wl,--build-id=sha1"
      -DLLVM_ENABLE_LIBCXX=ON
      -DLLVM_STATIC_LINK_CXX_STDLIB=ON
      -DLLVM_ENABLE_LLD=ON
      -DCMAKE_PREFIX_PATH="$deps"
      -DLLVM_ENABLE_ZLIB=FORCE_ON -DZLIB_ROOT="$deps"
      -DLLVM_ENABLE_ZSTD=FORCE_ON -DLLVM_USE_STATIC_ZSTD=ON
    )
  else
    cmake_args+=(
      -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN"
      -DCMAKE_OSX_SYSROOT="$SDKROOT"
      -DCMAKE_OSX_ARCHITECTURES="$(triple_cpu "$t")"
      -DLLVM_ENABLE_ZLIB=ON
      -DLLVM_ENABLE_ZSTD=OFF
    )
  fi
  cmake "${cmake_args[@]}"
  cmake --build "$b" --target flang -j "$JOBS"

  if [ -f "$b/bin/flang-$LLVM_MAJOR" ]; then
    bin="$b/bin/flang-$LLVM_MAJOR"
  elif [ -f "$b/bin/flang" ]; then
    bin="$b/bin/flang"
  else
    die "flang binary missing after build ($b/bin)"
  fi
  mkdir -p "$BUNDLE_DIR/bin"
  install -m 0755 "$bin" "$BUNDLE_DIR/bin/flang-$LLVM_MAJOR"
  ln -sfn "flang-$LLVM_MAJOR" "$BUNDLE_DIR/bin/flang"
  ln -sfn "flang" "$BUNDLE_DIR/bin/flang-new"
  ln -sfn "flang" "$BUNDLE_DIR/bin/$t-flang"
  render_flang_cfg "$t" > "$BUNDLE_DIR/bin/$t-flang.cfg"
}

build_flang_rt() {
  local t="$1" rt_subdir="$2"
  local b="$BUILD_DIR/flang/rt-$t" stage="$BUILD_DIR/flang/rt-stage-$t"
  local cflags rt_lib mod_count=0 mod
  local launcher=() cmake_args=()
  # Native PIC objects (lib/clang/** is exempt from check_bitcode); arch_flags already carries the
  # Linux CET/BTI hardening flags so check_cf_markers passes on libflang_rt.runtime.a.
  cflags="$(arch_flags "$t") -fPIC -O3 -DNDEBUG -g"
  mapfile -t launcher < <(cmake_launcher_args)
  fresh_dir "$b"
  fresh_dir "$stage"
  cmake_args=(
    -S "$ROOT_DIR/llvm/runtimes" -B "$b" -G Ninja "${launcher[@]}"
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX="$stage"
    -DCMAKE_C_COMPILER="$BUNDLE_DIR/bin/$t-clang"
    -DCMAKE_CXX_COMPILER="$BUNDLE_DIR/bin/$t-clang++"
    -DCMAKE_Fortran_COMPILER="$BUNDLE_DIR/bin/$t-flang"
    -DCMAKE_Fortran_COMPILER_WORKS=ON
    -DCMAKE_AR="$BUNDLE_DIR/bin/llvm-ar"
    -DCMAKE_RANLIB="$BUNDLE_DIR/bin/llvm-ranlib"
    -DCMAKE_C_FLAGS="$cflags"
    -DCMAKE_CXX_FLAGS="$cflags"
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    -DLLVM_ENABLE_RUNTIMES=flang-rt
    -DLLVM_ENABLE_EH=OFF
    -DLLVM_ENABLE_RTTI=OFF
    -DFLANG_RT_ENABLE_STATIC=ON
    -DFLANG_RT_ENABLE_SHARED=OFF
    -DFLANG_RT_FORTRAN_MODULES=ON
    -DFLANG_RT_INCLUDE_CUF=OFF
    -DFLANG_RT_INCLUDE_TESTS=OFF
  )
  if [ "$HOST_OS" = darwin ]; then
    cmake_args+=(
      -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN"
      -DCMAKE_OSX_SYSROOT="$SDKROOT"
      -DCMAKE_OSX_ARCHITECTURES="$(triple_cpu "$t")"
      -DCMAKE_Fortran_FLAGS="-isysroot $SDKROOT"
    )
  fi
  cmake "${cmake_args[@]}"
  cmake --build "$b" -j "$JOBS"
  cmake --install "$b"

  rt_lib="$(find "$stage" -name 'libflang_rt.runtime.a' -type f | head -n 1)"
  [ -n "$rt_lib" ] && [ -f "$rt_lib" ] || die "libflang_rt.runtime.a missing after flang-rt install"
  mkdir -p "$BUNDLE_DIR/lib/clang/$LLVM_MAJOR/lib/$rt_subdir"
  install -m 0644 "$rt_lib" "$BUNDLE_DIR/lib/clang/$LLVM_MAJOR/lib/$rt_subdir/libflang_rt.runtime.a"

  # Flatten intrinsic `.mod` files directly into `include/flang/` so flang finds them regardless of
  # OS version suffix in the target triple (e.g. darwin11.0.0 vs darwin27.0.0).
  fresh_dir "$BUNDLE_DIR/include/flang"
  while IFS= read -r mod; do
    [ -n "$mod" ] || continue
    install -m 0644 "$mod" "$BUNDLE_DIR/include/flang/$(basename "$mod")"
    mod_count=$((mod_count + 1))
  done < <(find "$stage" -name '*.mod' -type f | sort)
  [ "$mod_count" -gt 0 ] || die "flang-rt installed no intrinsic .mod files"
  [ -f "$BUNDLE_DIR/include/flang/iso_c_binding.mod" ] || die "iso_c_binding.mod missing after flang-rt install"
}
