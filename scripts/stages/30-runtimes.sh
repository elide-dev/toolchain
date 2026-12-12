# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Stage 30: LLVM runtimes for each Linux triple, cross-built by stage-1 clang with bare
# --target/--sysroot (NOT the cfg: its -rtlib=compiler-rt would break cmake probes before the
# builtins exist). Installed into both the stage-1 prefix (so stage-1 clang finds them in its
# own resource dir in later stages) and the bundle. --no-default-config keeps a rerun bare too:
# clang >= 16 auto-loads bin/<target>.cfg, and this stage installs those cfgs into stage 1.
# On both OSes it also builds the compiler-rt builtins for each WASM_TARGETS triple into the bundle
# (Linux with stage-1 clang, macOS with the bundle clang from stage 10).

stage_main() {
  local t
  apply_patches llvm "$ROOT_DIR/llvm"
  if [ "$HOST_OS" = darwin ]; then
    [ -x "$BUNDLE_DIR/bin/clang" ] || die "bundle clang missing; run 10-llvm-stage1"
    for t in $WASM_TARGETS; do build_wasm_builtins "$t" "$BUNDLE_DIR/bin"; done
    return 0
  fi
  [ -x "$STAGE1_DIR/bin/clang" ] || die "stage-1 clang missing; run 10-llvm-stage1"
  for t in $ALL_TARGETS; do
    build_builtins "$t"
    build_cxx_runtimes "$t"
    if [ "$(triple_libc "$t")" = gnu ]; then build_shared_cxx_runtimes "$t"; fi
  done
  for t in $WASM_TARGETS; do build_wasm_builtins "$t" "$STAGE1_DIR/bin"; done
  install_frontends "$STAGE1_DIR"
}

runtimes_common_args() {
  local t="$1" s="$STAGE1_DIR/bin" af
  af="--no-default-config $(arch_flags "$t")"
  printf '%s\n' \
    -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SHARED_LINKER_FLAGS="-Wl,--build-id=sha1" -DCMAKE_MODULE_LINKER_FLAGS="-Wl,--build-id=sha1" \
    -DCMAKE_C_FLAGS_RELEASE="-O3 -DNDEBUG -g" -DCMAKE_CXX_FLAGS_RELEASE="-O3 -DNDEBUG -g" \
    -DCMAKE_ASM_FLAGS_RELEASE="-O3 -DNDEBUG -g" \
    -DCMAKE_C_COMPILER="$s/clang" -DCMAKE_CXX_COMPILER="$s/clang++" -DCMAKE_ASM_COMPILER="$s/clang" \
    -DCMAKE_C_COMPILER_TARGET="$t" -DCMAKE_CXX_COMPILER_TARGET="$t" -DCMAKE_ASM_COMPILER_TARGET="$t" \
    -DCMAKE_SYSROOT="$(sysroot_of "$t")" \
    -DCMAKE_AR="$s/llvm-ar" -DCMAKE_RANLIB="$s/llvm-ranlib" -DCMAKE_NM="$s/llvm-nm" \
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_C_FLAGS="$af" -DCMAKE_CXX_FLAGS="$af" -DCMAKE_ASM_FLAGS="$af" \
    -DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=ON \
    -DCOMPILER_RT_INSTALL_PATH:STRING="lib/clang/$LLVM_MAJOR" \
    -DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON \
    -DCOMPILER_RT_BUILD_SANITIZERS=OFF -DCOMPILER_RT_BUILD_XRAY=OFF -DCOMPILER_RT_BUILD_LIBFUZZER=OFF \
    -DCOMPILER_RT_BUILD_MEMPROF=OFF -DCOMPILER_RT_BUILD_ORC=OFF -DCOMPILER_RT_BUILD_CTX_PROFILE=OFF \
    -DCOMPILER_RT_BUILD_GWP_ASAN=OFF
  runtime_cet_cmake_args "$t"
  llvm_link_jobs_args
  cmake_launcher_args
}

install_both() {
  cmake --install "$1" --prefix "$STAGE1_DIR"
  cmake --install "$1" --prefix "$BUNDLE_DIR"
}

build_builtins() {
  local t="$1" b="$BUILD_DIR/runtimes/$1/builtins" args=()
  mapfile -t args < <(runtimes_common_args "$t")
  fresh_dir "$b"
  cmake -S "$ROOT_DIR/llvm/runtimes" -B "$b" "${args[@]}" \
    -DLLVM_ENABLE_RUNTIMES=compiler-rt \
    -DCOMPILER_RT_BUILD_BUILTINS=ON -DCOMPILER_RT_BUILD_CRT=ON -DCOMPILER_RT_BUILD_PROFILE=OFF
  cmake --build "$b" -j "$JOBS"
  install_both "$b"
  if [ "$(triple_libc "$t")" = gnu ]; then
    ln -sfn "../../../../lib/clang/$LLVM_MAJOR/lib/$t/libclang_rt.builtins.a" \
      "$(sysroot_of "$t")/usr/lib/libclang_rt.builtins.a"
  fi
}

# build_wasm_builtins TRIPLE BINDIR — compiler-rt builtins only (no crt, profile or sanitizers) for
# a WebAssembly triple, built by BINDIR's clang and installed into the bundle. Freestanding, as
# wasi-sdk builds them (COMPILER_RT_BAREMETAL_BUILD, no -fPIC, an empty sysroot): no WASI sysroot
# exists here. clang looks for lib/clang/<major>/lib/<triple>/libclang_rt.builtins.a, the
# per-target runtime dir (ToolChain::getRuntimePath), with --target=wasm32-wasip1 normalized to
# wasm32-unknown-wasip1. CMAKE_SYSTEM_NAME=Generic keeps a macOS host from selecting APPLE paths
# (LLVM's HandleLLVMOptions rejects CMake's WASI platform, which wasi-sdk's standalone build uses).
build_wasm_builtins() {
  local t="$1" s="$2" b="$BUILD_DIR/runtimes/$1/builtins" f launcher=()
  f="$BUNDLE_DIR/lib/clang/$LLVM_MAJOR/lib/$t/libclang_rt.builtins.a"
  mapfile -t launcher < <(cmake_launcher_args)
  fresh_dir "$b"
  mkdir -p "$b/empty-sysroot"
  cmake -S "$ROOT_DIR/llvm/runtimes" -B "$b" -G Ninja "${launcher[@]}" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS_RELEASE="-O3 -DNDEBUG -g" -DCMAKE_CXX_FLAGS_RELEASE="-O3 -DNDEBUG -g" \
    -DCMAKE_ASM_FLAGS_RELEASE="-O3 -DNDEBUG -g" \
    -DCMAKE_SYSTEM_NAME=Generic \
    -DCMAKE_C_COMPILER="$s/clang" -DCMAKE_CXX_COMPILER="$s/clang++" -DCMAKE_ASM_COMPILER="$s/clang" \
    -DCMAKE_C_COMPILER_TARGET="$t" -DCMAKE_CXX_COMPILER_TARGET="$t" -DCMAKE_ASM_COMPILER_TARGET="$t" \
    -DCMAKE_C_FLAGS=--no-default-config -DCMAKE_CXX_FLAGS=--no-default-config \
    -DCMAKE_ASM_FLAGS=--no-default-config \
    -DCMAKE_SYSROOT="$b/empty-sysroot" \
    -DCMAKE_AR="$s/llvm-ar" -DCMAKE_RANLIB="$s/llvm-ranlib" -DCMAKE_NM="$s/llvm-nm" \
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
    -DCMAKE_INSTALL_PREFIX="$BUNDLE_DIR" \
    -DLLVM_ENABLE_RUNTIMES=compiler-rt \
    -DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=ON \
    -DCOMPILER_RT_INSTALL_PATH:STRING="lib/clang/$LLVM_MAJOR" \
    -DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON \
    -DCOMPILER_RT_BAREMETAL_BUILD=ON -DCOMPILER_RT_HAS_FPIC_FLAG=OFF \
    -DCOMPILER_RT_BUILD_BUILTINS=ON -DCOMPILER_RT_BUILD_CRT=OFF -DCOMPILER_RT_BUILD_PROFILE=OFF \
    -DCOMPILER_RT_BUILD_SANITIZERS=OFF -DCOMPILER_RT_BUILD_XRAY=OFF -DCOMPILER_RT_BUILD_LIBFUZZER=OFF \
    -DCOMPILER_RT_BUILD_MEMPROF=OFF -DCOMPILER_RT_BUILD_ORC=OFF -DCOMPILER_RT_BUILD_CTX_PROFILE=OFF \
    -DCOMPILER_RT_BUILD_GWP_ASAN=OFF -DCOMPILER_RT_INCLUDE_TESTS=OFF
  cmake --build "$b" -j "$JOBS"
  cmake --install "$b"
  [ -f "$f" ] || die "compiler-rt did not install $f"
}

build_cxx_runtimes() {
  local t="$1" b="$BUILD_DIR/runtimes/$1/cxx" args=() musl=OFF
  if [ "$(triple_libc "$t")" = musl ]; then musl=ON; fi
  mapfile -t args < <(runtimes_common_args "$t"; libcxxabi_libc_args "$t")
  # MemProf runtime (x86_64 gnu only). Later -D options override runtimes_common_args'
  # MEMPROF=OFF. The always-built libclang_rt.memprof.so must link against our sysroot: no
  # libstdc++ (SANITIZER_CXX_ABI=none), and lld + compiler-rt crt instead of the host ld.
  local memprof_args=()
  if memprof_supported "$t"; then
    memprof_args=(-DCOMPILER_RT_BUILD_MEMPROF=ON -DSANITIZER_CXX_ABI=none
      "-DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld -rtlib=compiler-rt -unwindlib=none -Wl,--build-id=sha1")
  fi
  fresh_dir "$b"
  cmake -S "$ROOT_DIR/llvm/runtimes" -B "$b" "${args[@]}" "${memprof_args[@]}" \
    -DLLVM_ENABLE_RUNTIMES="libunwind;libcxxabi;libcxx;compiler-rt" \
    -DCOMPILER_RT_BUILD_BUILTINS=OFF -DCOMPILER_RT_BUILD_CRT=OFF -DCOMPILER_RT_BUILD_PROFILE=ON \
    -DCOMPILER_RT_USE_BUILTINS_LIBRARY=ON \
    -DLIBUNWIND_USE_COMPILER_RT=ON -DLIBUNWIND_ENABLE_SHARED=OFF -DLIBUNWIND_ENABLE_STATIC=ON \
    -DLIBCXXABI_USE_COMPILER_RT=ON -DLIBCXXABI_USE_LLVM_UNWINDER=ON \
    -DLIBCXXABI_ENABLE_SHARED=OFF -DLIBCXXABI_ENABLE_STATIC=ON \
    -DLIBCXXABI_ENABLE_STATIC_UNWINDER=ON -DLIBCXXABI_STATICALLY_LINK_UNWINDER_IN_STATIC_LIBRARY=ON \
    -DLIBCXX_USE_COMPILER_RT=ON -DLIBCXX_HAS_MUSL_LIBC="$musl" \
    -DLIBCXX_ENABLE_SHARED=OFF -DLIBCXX_ENABLE_STATIC=ON \
    -DLIBCXX_STATICALLY_LINK_ABI_IN_STATIC_LIBRARY=ON \
    -DLIBCXX_HARDENING_MODE=fast \
    -DLIBUNWIND_ADDITIONAL_COMPILE_FLAGS="-flto=thin;-ffat-lto-objects" \
    -DLIBCXXABI_ADDITIONAL_COMPILE_FLAGS="-flto=thin;-ffat-lto-objects" \
    -DLIBCXX_ADDITIONAL_COMPILE_FLAGS="-flto=thin;-ffat-lto-objects" \
    -DLIBCXX_INCLUDE_TESTS=OFF -DLIBCXX_INCLUDE_BENCHMARKS=OFF \
    -DLIBCXXABI_INCLUDE_TESTS=OFF -DLIBUNWIND_INCLUDE_TESTS=OFF \
    -DLIBCXX_INSTALL_INCLUDE_DIR=include/c++/v1 \
    -DLIBCXX_INSTALL_INCLUDE_TARGET_DIR="include/$t/c++/v1" \
    -DLIBCXX_INSTALL_LIBRARY_DIR="lib/$t" \
    -DLIBCXXABI_INSTALL_LIBRARY_DIR="lib/$t" \
    -DLIBUNWIND_INSTALL_LIBRARY_DIR="lib/$t"
  cmake --build "$b" -j "$JOBS"
  install_both "$b"
}

# build_shared_cxx_runtimes TRIPLE — shared libc++, libc++abi and libunwind (gnu triples), for
# consumers that load the C++ runtime at run time (GraalVM Sulong's libsulong++). Bundle only, in
# lib/<t>/shared/: lld prefers a .so over a .a in the same search directory, so lib/<t> keeps only
# the archives and the cfg's -stdlib=libc++ -unwindlib=libunwind still link them statically, in
# stage 1 and in the bundle. Native code only (no LTO flags); each library finds the next through
# a $ORIGIN runpath (libc++.so.1 -> libc++abi.so.1 -> libunwind.so.1). STATIC_LIBRARY try-compiles
# make check_library_exists pass for libatomic, which the sysroot lacks (clang inlines atomics).
build_shared_cxx_runtimes() {
  local t="$1" b="$BUILD_DIR/runtimes/$1/cxx-shared" inst args=() dest
  inst="$b-install"; dest="$BUNDLE_DIR/lib/$t/shared"
  mapfile -t args < <(runtimes_common_args "$t"; libcxxabi_libc_args "$t")
  fresh_dir "$b"; rm -rf "$inst"
  # shellcheck disable=SC2016 # $ORIGIN is for the dynamic loader, not the shell
  cmake -S "$ROOT_DIR/llvm/runtimes" -B "$b" "${args[@]}" \
    "-DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld -rtlib=compiler-rt -unwindlib=none -Wl,--build-id=sha1" \
    -DCMAKE_INSTALL_PREFIX="$inst" \
    -DCMAKE_INSTALL_RPATH='$ORIGIN' -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON \
    -DLLVM_ENABLE_RUNTIMES="libunwind;libcxxabi;libcxx" \
    -DLIBUNWIND_USE_COMPILER_RT=ON -DLIBUNWIND_ENABLE_SHARED=ON -DLIBUNWIND_ENABLE_STATIC=OFF \
    -DLIBCXXABI_USE_COMPILER_RT=ON -DLIBCXXABI_USE_LLVM_UNWINDER=ON \
    -DLIBCXXABI_ENABLE_SHARED=ON -DLIBCXXABI_ENABLE_STATIC=OFF \
    -DLIBCXXABI_ENABLE_STATIC_UNWINDER=OFF -DLIBCXXABI_STATICALLY_LINK_UNWINDER_IN_SHARED_LIBRARY=OFF \
    -DLIBCXX_USE_COMPILER_RT=ON -DLIBCXX_HAS_MUSL_LIBC=OFF \
    -DLIBCXX_ENABLE_SHARED=ON -DLIBCXX_ENABLE_STATIC=OFF \
    -DLIBCXX_STATICALLY_LINK_ABI_IN_SHARED_LIBRARY=OFF \
    -DLIBCXX_HAS_ATOMIC_LIB=OFF \
    -DLIBCXX_HARDENING_MODE=fast \
    -DLIBCXX_INCLUDE_TESTS=OFF -DLIBCXX_INCLUDE_BENCHMARKS=OFF \
    -DLIBCXXABI_INCLUDE_TESTS=OFF -DLIBUNWIND_INCLUDE_TESTS=OFF \
    -DLIBCXX_INSTALL_LIBRARY_DIR=lib -DLIBCXXABI_INSTALL_LIBRARY_DIR=lib -DLIBUNWIND_INSTALL_LIBRARY_DIR=lib
  cmake --build "$b" -j "$JOBS"
  cmake --install "$b"
  rm -rf "$dest"; mkdir -p "$dest"
  cp -P "$inst"/lib/libc++.so* "$inst"/lib/libc++abi.so* "$inst"/lib/libunwind.so* "$dest/"
}
