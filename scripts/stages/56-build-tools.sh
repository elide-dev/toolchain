# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Stage 56: build and install permissive host build tools (`bmake`, `ninja`, `pkgconf`) using the
# bundle's own host compiler, preserving the glibc 2.17 / macOS 11 deployment floors, relocatable
# paths, and DWARF debug info (stage 90 extracts symbols and strips).

stage_main() {
  local t
  if [ "$HOST_OS" = linux ]; then
    t="$(bundle_triple_for_libc gnu)"
  else
    t="$ALL_TARGETS"
  fi
  [ -x "$BUNDLE_DIR/bin/$t-clang" ] || die "bundled host compiler missing ($BUNDLE_DIR/bin/$t-clang)"

  mkdir -p "$BUNDLE_DIR/bin" "$BUNDLE_DIR/share/elide-toolchain/licenses"
  build_host_bmake "$t"
  build_host_ninja "$t"
  build_host_pkgconf "$t"
}

host_tool_cflags() {
  local t="$1" build="$2"
  printf '%s -O2 -DNDEBUG -g -ffile-prefix-map=%s=.\n' "$(arch_flags "$t")" "$build"
}

host_tool_ldflags() {
  local t="$1"
  if [ "$HOST_OS" = linux ]; then
    printf '%s -Wl,--build-id=sha1\n' "$(arch_flags "$t")"
  else
    arch_flags "$t"
  fi
}

build_host_bmake() {
  local t="$1" tarball src build cflags ldflags env_args=()
  tarball="$CACHE_DIR/build-tools/bmake-$BMAKE_VERSION.tar.gz"
  fetch_pinned "$BMAKE_URL" "$BMAKE_SHA256" "$tarball"
  build="$BUILD_DIR/build-tools/bmake"
  fresh_dir "$build"
  tar -C "$build" -xzf "$tarball"
  src="$build/bmake"
  apply_patches bmake "$src"
  cflags="$(host_tool_cflags "$t" "$build")"
  ldflags="$(host_tool_ldflags "$t")"
  env_args=(
    "CC=$BUNDLE_DIR/bin/$t-clang"
    "AR=$BUNDLE_DIR/bin/llvm-ar"
    "RANLIB=$BUNDLE_DIR/bin/llvm-ranlib"
    "CFLAGS=$cflags"
    "LDFLAGS=$ldflags"
  )
  if [ "$HOST_OS" = darwin ]; then env_args+=("MACOSX_DEPLOYMENT_TARGET=$MACOS_MIN"); fi
  (
    cd "$src" || exit 1
    # `@EXEDIR@/../share/mk` resolves relative to bmake's own executable path (patch 0001)
    # with zero build-tree paths embedded in the binary.
    env "${env_args[@]}" ./configure --prefix=/usr --with-default-sys-path='@EXEDIR@/../share/mk'
    env "${env_args[@]}" sh ./make-bootstrap.sh
  )
  install -m 0755 "$src/bmake" "$BUNDLE_DIR/bin/bmake"
  fresh_dir "$BUNDLE_DIR/share/mk"
  sh "$src/mk/install-mk" -m 444 "$BUNDLE_DIR/share/mk"
  fresh_dir "$BUNDLE_DIR/share/elide-toolchain/licenses/bmake"
  install -m 0644 "$src/LICENSE" "$BUNDLE_DIR/share/elide-toolchain/licenses/bmake/LICENSE"
  # Ship the BSD-2-Clause notice from the installed mk/ macro library.
  sed -n '1,12p' "$src/mk/sys.mk" > "$BUNDLE_DIR/share/elide-toolchain/licenses/bmake/NOTICE.mk"
  chmod 0644 "$BUNDLE_DIR/share/elide-toolchain/licenses/bmake/NOTICE.mk"
}

build_host_ninja() {
  local t="$1" tarball src build out cflags ldflags cmake_args=()
  tarball="$CACHE_DIR/build-tools/ninja-$NINJA_VERSION.tar.gz"
  fetch_pinned "$NINJA_URL" "$NINJA_SHA256" "$tarball"
  build="$BUILD_DIR/build-tools/ninja"
  fresh_dir "$build"
  tar -C "$build" -xzf "$tarball"
  src="$build/ninja-$NINJA_VERSION"
  out="$build/out"
  cflags="$(host_tool_cflags "$t" "$build")"
  ldflags="$(host_tool_ldflags "$t")"
  cmake_args=(
    -S "$src" -B "$out" -G Ninja
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_CXX_COMPILER="$BUNDLE_DIR/bin/$t-clang++"
    -DCMAKE_AR="$BUNDLE_DIR/bin/llvm-ar"
    -DCMAKE_RANLIB="$BUNDLE_DIR/bin/llvm-ranlib"
    -DCMAKE_CXX_FLAGS="$cflags"
    -DCMAKE_EXE_LINKER_FLAGS="$ldflags"
    -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF
    -DBUILD_TESTING=OFF
  )
  if [ "$HOST_OS" = darwin ]; then
    cmake_args+=(-DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN" -DCMAKE_OSX_SYSROOT="${SDKROOT:-}")
  fi
  cmake "${cmake_args[@]}"
  ninja -C "$out" -j "$JOBS" ninja
  install -m 0755 "$out/ninja" "$BUNDLE_DIR/bin/ninja"
  fresh_dir "$BUNDLE_DIR/share/elide-toolchain/licenses/ninja"
  install -m 0644 "$src/COPYING" "$BUNDLE_DIR/share/elide-toolchain/licenses/ninja/COPYING"
  sed -n '1,34p' "$src/src/third_party/rapidhash/rapidhash.h" \
    > "$BUNDLE_DIR/share/elide-toolchain/licenses/ninja/LICENSE.rapidhash"
  sed -n '1,27p' "$src/src/third_party/emhash/hash_table8.hpp" \
    > "$BUNDLE_DIR/share/elide-toolchain/licenses/ninja/LICENSE.emhash"
  chmod 0644 \
    "$BUNDLE_DIR/share/elide-toolchain/licenses/ninja/LICENSE.rapidhash" \
    "$BUNDLE_DIR/share/elide-toolchain/licenses/ninja/LICENSE.emhash"
}

build_host_pkgconf() {
  local t="$1" tarball src build cflags ldflags objs=() s o
  tarball="$CACHE_DIR/build-tools/pkgconf-$PKGCONF_VERSION.tar.xz"
  fetch_pinned "$PKGCONF_URL" "$PKGCONF_SHA256" "$tarball"
  build="$BUILD_DIR/build-tools/pkgconf"
  fresh_dir "$build"
  tar -C "$build" -xJf "$tarball"
  src="$build/pkgconf-$PKGCONF_VERSION"
  cflags="$(host_tool_cflags "$t" "$build")"
  ldflags="$(host_tool_ldflags "$t")"

  # Minimal config.h matching libpkgconf/config.h.in; leave HAVE_DECL_REALLOCARRAY,
  # HAVE_DECL_PLEDGE, and HAVE_DECL_UNVEIL unset so libpkgconf/bsdstubs.c supplies
  # portable fallbacks compatible with glibc 2.17 and macOS 11.
  cat > "$src/libpkgconf/config.h" <<EOF
#define PACKAGE_VERSION "$PKGCONF_VERSION"
#define PACKAGE_NAME "pkgconf"
#define PACKAGE_BUGREPORT "https://github.com/pkgconf/pkgconf/issues"
#define HAVE_DLFCN_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDIO_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRINGS_H 1
#define HAVE_STRING_H 1
#define HAVE_SYS_STAT_H 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_UNISTD_H 1
#define HAVE_DECL_GETC_UNLOCKED 1
#define HAVE_DECL_MKDTEMP 1
#define HAVE_DECL_READLINKAT 1
#define HAVE_DECL_STRNDUP 1
EOF

  local srcs=(
    libpkgconf/argvsplit.c
    libpkgconf/audit.c
    libpkgconf/bsdstubs.c
    libpkgconf/buffer.c
    libpkgconf/bufferset.c
    libpkgconf/bytecode.c
    libpkgconf/cache.c
    libpkgconf/client.c
    libpkgconf/dependency.c
    libpkgconf/fileio.c
    libpkgconf/fragment.c
    libpkgconf/license.c
    libpkgconf/output.c
    libpkgconf/parser.c
    libpkgconf/path.c
    libpkgconf/personality.c
    libpkgconf/pkg.c
    libpkgconf/queue.c
    libpkgconf/tuple.c
    libpkgconf/variable.c
    libpkgconf/version.c
    cli/getopt_long.c
    cli/core.c
    cli/main.c
  )

  # Compile to .o files under $build/obj so macOS dsymutil retains object debug maps in stage 90.
  mkdir -p "$build/obj"
  for s in "${srcs[@]}"; do
    o="$build/obj/${s//\//_}.o"
    # shellcheck disable=SC2086 # intentional word splitting of compiler flag string
    "$BUNDLE_DIR/bin/$t-clang" $cflags \
      -D_DEFAULT_SOURCE -DPKGCONF_LITE \
      -I"$src" -I"$src/libpkgconf" -I"$src/cli" \
      -DSYSTEM_LIBDIR='"/usr/lib"' \
      -DSYSTEM_INCLUDEDIR='"/usr/include"' \
      -DPKG_DEFAULT_PATH='"/usr/lib/pkgconfig:/usr/share/pkgconfig"' \
      -Wno-unused-variable -Wno-unused-parameter \
      -c "$src/$s" -o "$o"
    objs+=("$o")
  done
  # shellcheck disable=SC2086 # intentional word splitting of linker flag string
  "$BUNDLE_DIR/bin/$t-clang" $ldflags "${objs[@]}" -o "$BUNDLE_DIR/bin/pkgconf"
  chmod 0755 "$BUNDLE_DIR/bin/pkgconf"
  fresh_dir "$BUNDLE_DIR/share/elide-toolchain/licenses/pkgconf"
  install -m 0644 "$src/COPYING" "$BUNDLE_DIR/share/elide-toolchain/licenses/pkgconf/COPYING"
  sed -n '1,62p' "$src/cli/getopt_long.c" \
    > "$BUNDLE_DIR/share/elide-toolchain/licenses/pkgconf/LICENSE.getopt_long"
  chmod 0644 "$BUNDLE_DIR/share/elide-toolchain/licenses/pkgconf/LICENSE.getopt_long"
}
