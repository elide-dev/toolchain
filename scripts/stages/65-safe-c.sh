# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Stage 65: the Safe C / Safe C++ add-on (docs/safe-c.md, issue #82). Off unless BUILD_SAFE_C=yes.
# Builds clang from the `safe-c` submodule (elide-tools/safe-c, Safe C on LLVM 23) with MLIR and
# ClangIR (ownership checks), installs it under libexec/safe-c with its own resource directory, adds
# the fork's header sets under share/safe-c and the POSIX sh front-ends under bin/, and writes
# $DIST_DIR/<name>-<ver>-<os>-<arch>-safe-c.tar.xz (+ .sha256). Self-contained: it reads nothing the
# main stages build, so `BUILD_SAFE_C=yes ./build.sh --only 65-safe-c` works from a bare checkout.
# Linux compiles with the released bundle SAFE_C_BUILD_BUNDLE (its gnu 2.17 sysroot, static libc++,
# lld, CET/BTI flags); darwin with Xcode's clang and the macOS floor, like stage 10's LLVM.

# shellcheck source=scripts/verify/hardening.sh
source "$ROOT_DIR/scripts/verify/hardening.sh"

stage_applies() { safe_c_enabled; }

stage_main() {
  local b="$BUILD_DIR/safe-c" src="$ROOT_DIR/safe-c" bb="" t args=() cf
  check_safe_c_source "$src"
  t="$(safe_c_default_triple)"
  fresh_dir "$b"
  if [ "$HOST_OS" = linux ]; then
    bb="$(fetch_safe_c_build_bundle "$b/build-bundle")"
    # ccache cannot see the cfg the <triple>-clang front-end auto-loads; hash it explicitly.
    if ccache_enabled; then export CCACHE_EXTRAFILES="${CCACHE_EXTRAFILES:+$CCACHE_EXTRAFILES:}$bb/bin/$t.cfg"; fi
  fi
  mapfile -t args < <(safe_c_cmake_args "$HOST_OS" "$bb" "$b/install")
  cmake -S "$src/llvm" -B "$b/llvm" "${args[@]}"
  # Only clang (with MLIR/ClangIR linked in) and its resource headers: no other tools.
  # -k 0: report every compile error in one CI run, not only the first.
  cmake --build "$b/llvm" -j "$JOBS" --target install-clang-stripped install-clang-resource-headers -- -k 0
  install_safe_c_tree "$b/install" "$src" "$BUNDLE_DIR"
  install_safe_c_frontends "$BUNDLE_DIR"
  cf="$(safe_c_cf_markers "$bb" "$t" "$b/probe")" || die "safe-c control-flow probe failed"
  if [ "$cf" = required ] && ! cf_note_ok "$(triple_cpu "$t")" "$("$bb/bin/llvm-readelf" -n "$BUNDLE_DIR/libexec/safe-c/bin/clang")"; then
    die "libexec/safe-c/bin/clang lacks the $(cf_marker_features "$(triple_cpu "$t")") property note the build bundle can produce"
  fi
  log "safe-c control-flow markers: $cf"
  safe_c_addon_json "$cf" > "$BUNDLE_DIR/share/safe-c/safe-c.addon.json"
  package_safe_c_addon
}

# check_safe_c_source DIR — the checkout is the pinned commit, unmodified.
check_safe_c_source() {
  local src="$1" gitlink head
  [ -e "$src/.git" ] || die "safe-c is not checked out (git submodule update --init --depth=1 --checkout safe-c)"
  gitlink="$(git -C "$ROOT_DIR" ls-files -s -- safe-c | awk '{print $2}')"
  [ "$gitlink" = "$SAFE_C_REV" ] || die "safe-c gitlink $gitlink differs from SAFE_C_REV $SAFE_C_REV"
  head="$(git -C "$src" rev-parse HEAD)"
  [ "$head" = "$SAFE_C_REV" ] || die "safe-c is at $head, not $SAFE_C_REV (git submodule update --init --depth=1 --checkout safe-c)"
  git -C "$src" diff --quiet HEAD -- || die "safe-c has modified tracked files (git -C safe-c checkout -- .)"
}

# fetch_safe_c_build_bundle DIR — the pinned released bundle for this host, checksum-verified,
# extracted into DIR; prints DIR.
fetch_safe_c_build_bundle() {
  local dir="$1" sha tarball t
  sha="$(safe_c_build_bundle_sha256 "$HOST_OS" "$HOST_ARCH")"
  [ -n "$sha" ] || die "no SAFE_C_BUILD_BUNDLE_SHA256_${HOST_OS^^}_${HOST_ARCH^^} in versions.env"
  tarball="$CACHE_DIR/safe-c/$(safe_c_build_bundle_asset "$HOST_OS" "$HOST_ARCH")"
  fetch_pinned "$(safe_c_build_bundle_url "$HOST_OS" "$HOST_ARCH")" "$sha" "$tarball"
  rm -rf "$dir"; mkdir -p "$dir"
  log "extracting $(basename "$tarball") into $dir"
  xz -T0 -dc "$tarball" | tar -C "$dir" --strip-components=1 -xf -
  t="$(safe_c_default_triple)"
  [ -x "$dir/bin/$t-clang" ] && [ -f "$dir/bin/$t.cfg" ] || die "$(basename "$tarball") has no $t-clang front-end"
  printf '%s\n' "$dir"
}

# safe_c_cmake_args OS BUILD_BUNDLE INSTALL_PREFIX — one CMake argument per line.
safe_c_cmake_args() {
  local os="$1" bb="$2" inst="$3" t af
  t="$(safe_c_default_triple)"
  printf '%s\n' \
    -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    "-DCMAKE_C_FLAGS_RELEASE=-O2 -DNDEBUG" "-DCMAKE_CXX_FLAGS_RELEASE=-O2 -DNDEBUG" \
    "-DCMAKE_INSTALL_PREFIX=$inst" \
    "-DLLVM_ENABLE_PROJECTS=clang;mlir" \
    -DCLANG_ENABLE_CIR=ON \
    "-DLLVM_TARGETS_TO_BUILD=X86;AArch64" \
    "-DLLVM_DEFAULT_TARGET_TRIPLE=$t" \
    "-DCLANG_VENDOR=Elide Safe C" \
    -DLLVM_ENABLE_ASSERTIONS=OFF \
    -DLLVM_BUILD_LLVM_DYLIB=OFF -DLLVM_LINK_LLVM_DYLIB=OFF -DCLANG_LINK_CLANG_DYLIB=OFF \
    -DCLANG_TOOL_CLANG_SHLIB_BUILD=OFF \
    -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF \
    -DLLVM_ENABLE_LIBXML2=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBPFM=OFF \
    -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_HTTPLIB=OFF -DLLVM_ENABLE_FFI=OFF \
    -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_EXAMPLES=OFF \
    -DLLVM_INCLUDE_DOCS=OFF -DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF \
    -DCLANG_TOOL_C_INDEX_TEST_BUILD=OFF \
    -DMLIR_INCLUDE_TESTS=OFF -DMLIR_INCLUDE_INTEGRATION_TESTS=OFF -DMLIR_INCLUDE_DOCS=OFF \
    -DLLVM_FORCE_VC_REPOSITORY=https://github.com/elide-tools/safe-c.git
  llvm_link_jobs_args
  llvm_cache_args
  if [ "$os" = linux ]; then
    af="$(arch_flags "$t")"
    printf '%s\n' \
      "-DCMAKE_C_COMPILER=$bb/bin/$t-clang" "-DCMAKE_CXX_COMPILER=$bb/bin/$t-clang++" \
      "-DCMAKE_ASM_COMPILER=$bb/bin/$t-clang" \
      "-DCMAKE_AR=$bb/bin/llvm-ar" "-DCMAKE_RANLIB=$bb/bin/llvm-ranlib" "-DCMAKE_NM=$bb/bin/llvm-nm" \
      "-DCMAKE_STRIP=$bb/bin/llvm-strip" \
      "-DCMAKE_C_FLAGS=$af" "-DCMAKE_CXX_FLAGS=$af" \
      -DCMAKE_EXE_LINKER_FLAGS=-Wl,--build-id=sha1 \
      -DLLVM_ENABLE_LIBCXX=ON -DLLVM_STATIC_LINK_CXX_STDLIB=ON -DLLVM_ENABLE_LLD=ON
  else
    printf '%s\n' \
      "-DCMAKE_C_COMPILER=$(xcrun -f clang)" "-DCMAKE_CXX_COMPILER=$(xcrun -f clang++)" \
      "-DCMAKE_OSX_DEPLOYMENT_TARGET=$MACOS_MIN" "-DCMAKE_OSX_SYSROOT=${SDKROOT:-}" \
      "-DCMAKE_OSX_ARCHITECTURES=$(triple_cpu "$t")"
  fi
}

# safe_c_cf_markers BUILD_BUNDLE TRIPLE DIR — "none" on darwin (no such note). On Linux the build
# bundle must compile and link a probe built with the triple's control-flow flag (any failure dies:
# a broken build bundle is not a missing marker). "required" when the probe keeps the GNU property
# note; "unavailable" when it links without the note, allowed only for a SAFE_C_BUILD_BUNDLE listed
# in SAFE_C_CF_UNMARKED_BUNDLES (released before marked runtimes), else it dies.
safe_c_cf_markers() {
  local bb="$1" t="$2" d="$3"
  [ "$(triple_os "$t")" = linux ] || { echo none; return 0; }
  mkdir -p "$d"
  printf '#include <string>\nint main(int c, char **) { return (int)std::string(c, 0).size(); }\n' > "$d/probe.cpp"
  # shellcheck disable=SC2046
  "$bb/bin/$t-clang++" $(hardening_flags "$t") -O2 "$d/probe.cpp" -o "$d/probe" >&2 ||
    die "build bundle $SAFE_C_BUILD_BUNDLE cannot compile and link the control-flow probe for $t"
  if cf_note_ok "$(triple_cpu "$t")" "$("$bb/bin/llvm-readelf" -n "$d/probe")"; then
    echo required
  elif safe_c_cf_unmarked_allowed "$SAFE_C_BUILD_BUNDLE"; then
    warn "build bundle $SAFE_C_BUILD_BUNDLE predates CET/BTI-marked runtimes; the add-on's clang will lack the note"
    echo unavailable
  else
    die "build bundle $SAFE_C_BUILD_BUNDLE links the probe without the $(cf_marker_features "$(triple_cpu "$t")") property note and is not in SAFE_C_CF_UNMARKED_BUNDLES"
  fi
}

# install_safe_c_tree INSTALL_PREFIX SAFE_C_SRC BUNDLE — the add-on's files in the bundle layout:
# libexec/safe-c/bin/{clang,clang++}, libexec/safe-c/lib/clang/<fork major>/ (its own resource dir with
# safec.h and the apinotes), libexec/safe-c/include -> ../../include (Linux: the bundle's libc++
# headers, found exactly where the bundle's clang finds them), share/safe-c/{safe-c-std,
# safe-c-types,safe-cxx-std}/ (headers only: no tests, misuse cases or sample programs) and
# share/safe-c/licenses/LICENSE.TXT.
install_safe_c_tree() {
  local inst="$1" src="$2" dest="$3" d s r m x f
  m="$(safe_c_llvm_major "$src")" || die "cannot read the safe-c LLVM major"
  r="lib/clang/$m"
  d="$dest/libexec/safe-c"; s="$dest/share/safe-c"
  [ -x "$inst/bin/clang" ] || die "no clang in $inst"
  [ -d "$inst/$r/include" ] || die "no resource directory $inst/$r (safe-c is LLVM $m)"
  rm -rf "$d" "$s"
  mkdir -p "$d/bin" "$d/lib/clang" "$s/licenses"
  cp -L "$inst/bin/clang" "$d/bin/clang"
  chmod 0755 "$d/bin/clang"
  ln -s clang "$d/bin/clang++"
  cp -R "$inst/$r" "$d/lib/clang/"
  if [ "$HOST_OS" = linux ]; then ln -s ../../include "$d/include"; fi
  for x in safe-c-std safe-c-types safe-cxx-std; do
    [ -d "$src/$x" ] || die "safe-c has no $x/"
    while IFS= read -r f; do
      mkdir -p "$s/$x/$(dirname "$f")"
      cp "$src/$x/$f" "$s/$x/$f"
    done < <(cd "$src/$x" && find . \( -name tests -o -name misuse -o -name programs \) -prune -o \
               -type f \( -name '*.h' -o -name '*.hpp' -o -name README.md \) -print | sed 's#^\./##' | sort)
  done
  install -m 0644 "$src/LICENSE.TXT" "$s/licenses/LICENSE.TXT"
}

# package_safe_c_addon — $DIST_DIR/<asset> (+ .sha256) holding only safe_c_addon_paths.
package_safe_c_addon() {
  local base p paths=() archive level tar_flags=()
  base="$(dirname "$BUNDLE_DIR")"
  while IFS= read -r p; do
    [ -e "$base/$p" ] || die "safe-c add-on: missing $p (run 65-safe-c)"
    paths+=("$p")
  done < <(safe_c_addon_paths)
  level="$(xz_level)"
  if [ "$HOST_OS" = darwin ]; then tar_flags=(--no-xattrs --no-mac-metadata); fi
  archive="$DIST_DIR/$(safe_c_asset_name)"
  mkdir -p "$DIST_DIR"
  rm -f "$archive" "$archive.sha256"
  COPYFILE_DISABLE=1 tar -C "$base" "${tar_flags[@]}" -cf - "${paths[@]}" | xz -T0 "-$level" > "$archive.tmp"
  mv "$archive.tmp" "$archive"
  printf '%s  %s\n' "$(sha256_of "$archive")" "${archive##*/}" > "$archive.sha256"
  log "wrote $archive"
}
