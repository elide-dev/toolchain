#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"
T="$(mktemp -d)"
ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 ELIDE_OUT_DIR="$T/out"
export ELIDE_HOST_OS ELIDE_HOST_ARCH ELIDE_OUT_DIR
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"
G=x86_64-unknown-linux-gnu M=x86_64-unknown-linux-musl

# --- matrix -----------------------------------------------------------------------------------
assert_eq "$(triple_sanitizers $G)" "asan lsan tsan msan ubsan safestack"
assert_eq "$(triple_sanitizers aarch64-unknown-linux-gnu)" "asan lsan tsan msan ubsan safestack hwasan"
assert_eq "$(triple_sanitizers $M)" "ubsan"
assert_eq "$(triple_sanitizers arm64-apple-darwin)" "asan tsan ubsan"
assert_eq "$(BUILD_SANITIZERS=no triple_sanitizers $G)" ""
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes triple_variants $G)" "asan tsan msan cfi"
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes triple_variants $M)" "cfi"
assert_eq "$(BUILD_SANITIZER_VARIANTS=no triple_variants $G)" ""
assert_eq "$(BUILD_SANITIZER_VARIANTS=no triple_variants $M)" ""
assert_eq "$(BUILD_SANITIZERS=no BUILD_SANITIZER_VARIANTS=yes triple_variants $M)" ""
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes CFI_VARIANT_LIBCS=gnu triple_variants $M)" ""
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes all_variants)" "asan tsan msan cfi"
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes ALL_TARGETS=$M all_variants)" "cfi"
assert_eq "$(variant_names)" "asan tsan msan cfi"
# front-ends: runtime sanitizers plus cfi where the CPU and libc qualify, add-ons built or not
assert_eq "$(triple_frontends $G)" "asan lsan tsan msan ubsan safestack cfi"
assert_eq "$(BUILD_SANITIZER_VARIANTS=no triple_frontends $M)" "ubsan cfi"
assert_eq "$(triple_frontends aarch64-unknown-linux-gnu)" "asan lsan tsan msan ubsan safestack hwasan"
assert_eq "$(triple_frontends aarch64-unknown-linux-musl)" "ubsan"
assert_eq "$(triple_frontends arm64-apple-darwin)" "asan tsan ubsan"
assert_eq "$(BUILD_SANITIZERS=no triple_frontends $G)" ""
assert_eq "$(triple_sanitizers $G)" "asan lsan tsan msan ubsan safestack" "cfi has no runtime"
assert_eq "$(san_flag cfi)" "cfi"
assert_ok san_is_cfi cfi
assert_fails san_is_cfi asan
assert_fails san_cmake cfi
# add-ons are x86_64-only (SANITIZER_VARIANT_CPUS)
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes triple_variants aarch64-unknown-linux-gnu)" ""
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes ALL_TARGETS="aarch64-unknown-linux-gnu aarch64-unknown-linux-musl" all_variants)" ""
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes triple_variants aarch64-unknown-linux-musl)" ""
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes triple_variants arm64-apple-darwin)" ""
assert_ok triple_has_libfuzzer $G
assert_fails triple_has_libfuzzer $M
assert_eq "$(san_flag msan)" "memory"
assert_eq "$(san_cmake msan)" "MemoryWithOrigins"
assert_eq "$(san_symbol tsan)" "__tsan_"
assert_eq "$(san_report asan)" "heap-buffer-overflow"
assert_contains "$(san_runtimes asan)" "asan_static"
assert_fails san_flag bogus
# safestack: runtime only (no add-on, no report); the fixture is a probe, not a bug
assert_eq "$(san_flag safestack)" "safe-stack"
assert_eq "$(san_runtimes safestack)" "safestack"
assert_fails san_report safestack
assert_fails san_cmake safestack
assert_fails san_symbol safestack
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes triple_variants $G)" "asan tsan msan cfi" "safestack has no add-on"
assert_eq "$(crt_sanitizers_to_build $G)" "asan;tsan;msan;ubsan_minimal;safestack"
assert_eq "$(crt_sanitizers_to_build aarch64-unknown-linux-gnu)" "asan;tsan;msan;ubsan_minimal;safestack;hwasan"
assert_eq "$(crt_sanitizers_to_build $M)" "ubsan_minimal"
for s in asan tsan msan ubsan lsan hwasan safestack; do assert_file "$ROOT_DIR/tests/fixtures/sanitizers/$s.c"; done

# --- variant libc++ options stay in sync with stage 30's pass 2 (except the unwinder merge) -----
stage30="$(sed -n '/^build_cxx_runtimes()/,/^}/p' "$ROOT_DIR/scripts/stages/30-runtimes.sh")"
mine="$(san_cxx_args $G | xargs)"
while IFS= read -r opt; do
  case "$opt" in -DLIBCXXABI_STATICALLY_LINK_UNWINDER_IN_STATIC_LIBRARY=*) continue ;; esac
  assert_contains " $mine " " ${opt//\"/} " "san_cxx_args has stage 30's $opt"
done < <(grep -oE -- '-D(LIBUNWIND|LIBCXXABI|LIBCXX)_[A-Z_]+=[^ \\]*' <<< "$stage30" | sed "s/\$t/$G/; s/\"//g; s/\$musl/OFF/")
assert_contains "$mine" "-DLIBCXXABI_STATICALLY_LINK_UNWINDER_IN_STATIC_LIBRARY=OFF"

# --- compiler-rt is split between stages 30 and 31, never built twice ---------------------------
# Stage 30: builtins/crt (pass 1), profile + memprof (pass 2, x86_64 gnu). Stage 31: sanitizers and
# libFuzzer only. Each stage's own -D options (later ones override runtimes_common_args).
s30="$(cat "$ROOT_DIR/scripts/stages/30-runtimes.sh")"
s31="$(sed -n '/^build_sanitizer_runtimes()/,/^}/p' "$ROOT_DIR/scripts/stages/31-sanitizer-runtimes.sh")"
for o in BUILTINS=OFF CRT=OFF PROFILE=OFF MEMPROF=OFF XRAY=OFF ORC=OFF CTX_PROFILE=OFF GWP_ASAN=OFF SANITIZERS=ON; do
  assert_contains "$s31" "-DCOMPILER_RT_BUILD_$o" "stage 31 sets COMPILER_RT_BUILD_$o"
done
assert_contains "$s30" "-DCOMPILER_RT_BUILD_SANITIZERS=OFF" "stage 30 leaves sanitizers to stage 31"
assert_contains "$s30" "-DCOMPILER_RT_BUILD_LIBFUZZER=OFF" "stage 30 leaves libFuzzer to stage 31"
assert_contains "$s30" "memprof_args=(-DCOMPILER_RT_BUILD_MEMPROF=ON" "stage 30 keeps the memprof runtime"
assert_not_contains "$s31" "SANITIZER_CXX_ABI=none" "memprof's ABI setting stays in stage 30"
# san_runtimes_base_args is stage 30's runtimes_common_args minus what stage 31/60 set themselves.
common="$(STAGE1_DIR=/s1; source "$ROOT_DIR/scripts/stages/30-runtimes.sh"; runtimes_common_args $G)"
while IFS= read -r opt; do
  assert_contains "$common" "$opt" "san_runtimes_base_args matches stage 30: $opt"
done < <(STAGE1_DIR=/s1 san_runtimes_base_args $G)
# CET-aware libunwind and compiler-rt in stage 30 and in the stage-31/60 runtimes builds (x86_64 only).
for o in -DLIBUNWIND_ENABLE_CET=ON -DCOMPILER_RT_ENABLE_CET=ON; do
  assert_contains "$common" "$o" "stage 30 passes $o"
  assert_contains "$(STAGE1_DIR=/s1 san_runtimes_base_args $M)" "$o" "stages 31/60 pass $o"
  assert_not_contains "$(STAGE1_DIR=/s1 san_runtimes_base_args aarch64-unknown-linux-gnu)" "$o" "no $o on aarch64"
done
for f in "$ROOT_DIR"/scripts/stages/31-sanitizer-runtimes.sh "$ROOT_DIR"/scripts/stages/60-sanitizer-addons.sh; do
  # shellcheck disable=SC2016 # literal source text
  assert_contains "$(cat "$f")" 'apply_patches llvm "$ROOT_DIR/llvm"' "${f##*/} builds from the patched llvm tree"
done

# --- stage 60: instrumented libelidealloc-shim and the sysroot farm (fake compiler and ar) -----
(
  export BUNDLE_DIR="$T/b" BUILD_DIR="$T/build" TOOLCHAIN_ROOT="$T/b"   # as stage_main exports
  # shellcheck source=scripts/stages/60-sanitizer-addons.sh
  source "$ROOT_DIR/scripts/stages/60-sanitizer-addons.sh"
  mkdir -p "$BUNDLE_DIR/bin" "$BUNDLE_DIR/sysroot/$G/usr/lib/pkgconfig" "$BUNDLE_DIR/sysroot/$G/usr/include" "$BUNDLE_DIR/sysroot/$G/lib64"
  # shellcheck disable=SC2016 # fake tools: their $ expand when they run
  printf '#!/bin/sh\necho "$*" >> "%s/cc.log"\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && : > "$2"; shift; done\n' "$T" > "$BUNDLE_DIR/bin/$G-clang++"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nout=$2; shift 2; cat "$@" > "$out"\n' > "$BUNDLE_DIR/bin/llvm-ar"
  chmod +x "$BUNDLE_DIR/bin/$G-clang++" "$BUNDLE_DIR/bin/llvm-ar"
  sr="$BUNDLE_DIR/sysroot/$G"
  for f in libz.a libzstd.a libcrypto.a libcrypto.so libcrypto.so.1 libmimalloc.a libelidealloc-shim.a libc.so; do echo base > "$sr/usr/lib/$f"; done
  echo pc > "$sr/usr/lib/pkgconfig/zlib.pc"; ln -s ../lib/ld-linux-x86-64.so.2 "$sr/lib64/ld-linux-x86-64.so.2"
  build_variant_elidealloc_shim $G msan
  log="$(cat "$T/cc.log")"
  assert_contains "$log" "--config=$BUNDLE_DIR/share/elide-toolchain/sanitizers/$G-msan.cfg" "shim compiled with the msan layer"
  assert_contains "$log" "backend-forward.cc"
  assert_not_contains "$log" "backend-mimalloc.cc" "variant shim never uses mi_heap_*"
  assert_contains "$log" "-flto=thin"
  v="$(variant_dir $G msan)/usr/lib"
  assert_file "$v/libelidealloc-shim.a"
  for f in libz.a libcrypto.a libmimalloc.a; do echo inst > "$v/$f"; done
  echo extra > "$v/libnotinbase.a"
  assemble_variant_sysroot $G msan
  farm="$BUNDLE_DIR/sysroot/$G+msan"
  for f in libz.a libcrypto.a libmimalloc.a libelidealloc-shim.a; do
    assert_ok test -f "$farm/usr/lib/$f"; assert_fails test -L "$farm/usr/lib/$f"
  done
  assert_eq "$(cat "$farm/usr/lib/libz.a")" "inst"
  assert_eq "$(readlink "$farm/usr/lib/libzstd.a")" "../../../$G/usr/lib/libzstd.a" "unreplaced archives are relative links"
  assert_eq "$(cat "$farm/usr/lib/libzstd.a")" "base"
  assert_fails test -e "$farm/usr/lib/libcrypto.so"   # no .so beside a replaced .a (lld prefers .so)
  assert_fails test -e "$farm/usr/lib/libcrypto.so.1"
  assert_ok test -L "$farm/usr/lib/libc.so"
  assert_fails test -e "$farm/usr/lib/libnotinbase.a"  # only archives the base ships are replaced
  assert_eq "$(readlink "$farm/usr/include")" "../../$G/usr/include"
  assert_eq "$(readlink "$farm/lib64")" "../$G/lib64"
  assert_eq "$(cat "$farm/usr/lib/pkgconfig/zlib.pc")" "pc"
  assert_eq "$(find "$farm" -type l -lname '/*' | head -1)" "" "farm symlinks are relative"
  # a bundle without libelidealloc-shim (stage 35 not run) gets none in the add-on
  rm -f "$sr/usr/lib/libelidealloc-shim.a" "$v/libelidealloc-shim.a"
  build_variant_elidealloc_shim $G tsan
  assert_fails test -e "$(variant_dir $G tsan)/usr/lib/libelidealloc-shim.a"
  # cfi: no allocator shims, so the farm links the base libmimalloc.a / libelidealloc-shim.a.
  echo base > "$sr/usr/lib/libelidealloc-shim.a"
  vc="$(variant_dir $G cfi)/usr/lib"; mkdir -p "$vc"; echo cfi > "$vc/libz.a"
  assemble_variant_sysroot $G cfi
  farm="$BUNDLE_DIR/sysroot/$G+cfi"
  assert_eq "$(cat "$farm/usr/lib/libz.a")" "cfi"
  assert_fails test -L "$farm/usr/lib/libz.a"
  for f in libmimalloc.a libelidealloc-shim.a; do
    assert_eq "$(readlink "$farm/usr/lib/$f")" "../../../$G/usr/lib/$f" "cfi farm keeps the base $f"
    assert_eq "$(cat "$farm/usr/lib/$f")" "base"
  done
  assert_eq "$(find -L "$farm/usr/lib" -type l | head -1)" "" "cfi farm has no dangling archive links"
  s60="$(sed -n '/^stage_main()/,/^}/p' "$ROOT_DIR/scripts/stages/60-sanitizer-addons.sh")"
  # shellcheck disable=SC2016 # literal source text
  assert_contains "$s60" 'if variant_uses_alloc_shim "$s"; then
        build_mimalloc_shim "$t" "$s"
        build_variant_elidealloc_shim "$t" "$s"
      fi' "stage 60 skips the allocator shims for cfi"
  # shellcheck disable=SC2016 # literal source text
  assert_contains "$(sed -n '/^build_variant_components()/,/^}/p' "$ROOT_DIR/scripts/stages/60-sanitizer-addons.sh")" \
    'export CFI_COMPONENT="$c"' "each recipe sees its component name"
  [ "$FAILURES" -eq 0 ]
) || _fail "stage 60 farm/shim tests (see above)"

# --- compile layer and recipe hooks --------------------------------------------------------------
TOOLCHAIN_ROOT=/tc
assert_not_contains "$(target_cflags $G)" "--config="
assert_contains "$(SANITIZER_LAYER=msan target_cflags $G)" \
  "--config=/tc/share/elide-toolchain/sanitizers/$G-msan.cfg -L/tc/lib/$G/msan"
assert_contains "$(SANITIZER_LAYER=asan target_cflags $G)" "-isystem /tc/include/$G/asan/c++/v1"
assert_eq "$(component_variant_args aws-lc)" ""
assert_eq "$(SANITIZER_LAYER=msan component_variant_args aws-lc)" "-DOPENSSL_NO_ASM=1"
assert_eq "$(SANITIZER_LAYER=asan component_variant_args aws-lc)" ""
assert_eq "$(SANITIZER_LAYER=msan component_variant_args openssl)" "no-asm"
assert_eq "$(SANITIZER_LAYER=cfi component_variant_args zlib)" ""
assert_eq "$(SANITIZER_LAYER=cfi component_variant_args aws-lc)" ""
# cfi layer: pure ThinLTO bitcode (-fno-fat-lto-objects after the profile's -ffat-lto-objects), and
# a component's ignorelist from src/cfi/ when one exists.
cf="$(SANITIZER_LAYER=cfi target_cflags $M)"
assert_contains "$cf" "--config=/tc/share/elide-toolchain/sanitizers/$M-cfi.cfg -L/tc/lib/$M/cfi"
assert_eq "${cf##* }" "-fno-fat-lto-objects" "-fno-fat-lto-objects comes last"
# ...and never beside -ffat-lto-objects: clang then runs code generation on unlowered cfi checks.
assert_not_contains " $cf " " -ffat-lto-objects " "cfi drops the profile's -ffat-lto-objects"
assert_contains " $(SANITIZER_LAYER=asan target_cflags $G) " " -ffat-lto-objects " "other layers keep it"
assert_contains " $(target_cflags $M) " " -ffat-lto-objects " "the base build keeps it"
assert_eq "$(SANITIZER_LAYER=cfi sanitizer_layer_filter_flags -O2 -ffat-lto-objects -g)" "-O2 -g"
assert_eq "$(SANITIZER_LAYER=msan sanitizer_layer_filter_flags -O2 -ffat-lto-objects -g)" "-O2 -ffat-lto-objects -g"
assert_not_contains "$cf" "-fsanitize-ignorelist"
assert_not_contains "$(SANITIZER_LAYER=asan target_cflags $G)" "-fno-fat-lto-objects"
mkdir -p "$T/src/cfi"; : > "$T/src/cfi/zlib.ignorelist.txt"
assert_contains "$(CFI_SRC_DIR="$T/src/cfi" CFI_COMPONENT=zlib SANITIZER_LAYER=cfi target_cflags $M)" \
  "-fsanitize-ignorelist=$T/src/cfi/zlib.ignorelist.txt"
assert_not_contains "$(CFI_SRC_DIR="$T/src/cfi" CFI_COMPONENT=zstd SANITIZER_LAYER=cfi target_cflags $M)" "-fsanitize-ignorelist"
assert_not_contains "$(CFI_SRC_DIR="$T/src/cfi" CFI_COMPONENT=zlib SANITIZER_LAYER=asan target_cflags $G)" "-fsanitize-ignorelist"

# --- stage 60 variant libc++ and stage 31's cfi ignorelist --------------------------------------
assert_ok variant_uses_alloc_shim asan
assert_ok variant_uses_alloc_shim msan
assert_fails variant_uses_alloc_shim cfi
va="$(variant_cxx_args $G msan)"
assert_contains "$va" "-DLLVM_USE_SANITIZER=MemoryWithOrigins"
assert_contains "$va" "-DCMAKE_CXX_FLAGS=--no-default-config $(arch_flags $G)"
assert_not_contains "$va" "-fsanitize=cfi"
vc="$(variant_cxx_args $M cfi)"
assert_not_contains "$vc" "LLVM_USE_SANITIZER" "LLVM_USE_SANITIZER has no CFI value"
for v in CMAKE_C_FLAGS CMAKE_CXX_FLAGS; do
  assert_contains "$vc" "-D$v=--no-default-config $(arch_flags $M) -fsanitize=cfi -flto=thin -fvisibility=hidden -fsanitize-cfi-icall-generalize-pointers -fno-fat-lto-objects"
done
for v in LIBUNWIND LIBCXXABI LIBCXX; do
  assert_contains "$vc" "-D${v}_ADDITIONAL_COMPILE_FLAGS=-flto=thin;-fno-fat-lto-objects" "cfi $v is pure bitcode"
done
# the cfi overrides come after san_cxx_args' fat-LTO defaults in stage 60's cmake line
# shellcheck disable=SC2016 # literal source text
assert_contains "$(sed -n '/^build_variant_cxx()/,/^}/p' "$ROOT_DIR/scripts/stages/60-sanitizer-addons.sh")" \
  '"${args[@]}" "${cxx[@]}" "${var[@]}"'
assert_ok any_cfi_triple
assert_eq "$(ALL_TARGETS="aarch64-unknown-linux-musl aarch64-unknown-linux-gnu" any_cfi_triple && echo yes)" "" "no cfi on aarch64"
mkdir -p "$T/fake-src/llvm/compiler-rt/lib/cfi"
echo '[cfi-unrelated-cast]' > "$T/fake-src/llvm/compiler-rt/lib/cfi/cfi_ignorelist.txt"
ROOT_DIR="$T/fake-src" install_cfi_ignorelist "$T/res"
assert_eq "$(cat "$T/res/lib/clang/$LLVM_MAJOR/share/cfi_ignorelist.txt")" "[cfi-unrelated-cast]"
# shellcheck disable=SC2016 # literal source text
assert_contains "$(sed -n '/^stage_main()/,/^}/p' "$ROOT_DIR/scripts/stages/31-sanitizer-runtimes.sh")" \
  '  install_cfi_ignorelist "$STAGE1_DIR"; install_cfi_ignorelist "$BUNDLE_DIR"'
# ...unconditionally: bundles without a cfi add-on (aarch64) need the ignorelist too (issue #73)
assert_not_contains "$(sed -n '/^stage_main()/,/^}/p' "$ROOT_DIR/scripts/stages/31-sanitizer-runtimes.sh")" "any_cfi_triple"
# cfi_archive_typed: some member's IR has !type metadata (fake llvm-ar/llvm-dis over plain files)
mkdir -p "$T/cb"
# shellcheck disable=SC2016 # fake tools: their $ expand when they run
printf '#!/bin/sh\n[ "$1" = x ] && printf "define void @f() !type !0\\n" > a.o && printf "define void @g()\\n" > b.o\n' > "$T/cb/llvm-ar"
# shellcheck disable=SC2016
printf '#!/bin/sh\ncat "$1" > "$3"\n' > "$T/cb/llvm-dis"
chmod +x "$T/cb/llvm-ar" "$T/cb/llvm-dis"
assert_ok cfi_archive_typed "$T/cb" /x.a
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = x ] && printf "define void @g()\\n" > b.o\n' > "$T/cb/llvm-ar"
assert_fails cfi_archive_typed "$T/cb" /x.a

# --- cfi add-on verification (fake compilers whose outputs are shell scripts) --------------------
for f in cfi-icall.c cfi-vcall.cpp; do assert_file "$ROOT_DIR/tests/fixtures/sanitizers/$f"; done
assert_contains "$(cat "$ROOT_DIR/tests/fixtures/sanitizers/cfi-icall.c")" 'printf("reached\n")'
assert_contains "$(cat "$ROOT_DIR/tests/fixtures/sanitizers/cfi-vcall.cpp")" 'std::printf("reached\n")'
(
  VERIFY_FAILURES=0
  pass() { printf 'ok    %s\n' "$1"; }
  fail() { printf 'FAIL  %s: %s\n' "$1" "$2"; VERIFY_FAILURES=$((VERIFY_FAILURES + 1)); }
  # shellcheck source=scripts/verify/sanitizers.sh
  source "$ROOT_DIR/scripts/verify/sanitizers.sh"
  C="$T/cfi-root"; mkdir -p "$C/bin"
  # fake DRIVER BODY: a compiler that writes an executable script with BODY to its -o file and
  # records its arguments.
  fake() {
    # shellcheck disable=SC2016 # expands when the fake compiler runs
    printf '#!/bin/sh\necho "$*" >> "%s/args.log"\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && { printf "#!/bin/sh\\n%s\\n" > "$2"; chmod +x "$2"; }; shift; done\n' \
      "$T" "$2" > "$C/bin/$1"
    chmod +x "$C/bin/$1"
  }
  canaries() { # CFI_BODY PLAIN_BODY
    for d in clang clang++; do fake "$M-cfi-$d" "$1"; fake "$M-$d" "$2"; done
    check_cfi_canaries "$C" "$M"
  }
  trapped='kill -ILL \$\$'; ok='echo reached'
  out="$(canaries "$trapped" "$ok")"
  assert_contains "$out" "ok    cfi canary icall $M"
  assert_contains "$out" "ok    cfi canary vcall $M"
  assert_contains "$out" "ok    cfi negative control $M"
  assert_contains "$(cat "$T/args.log")" "-O1 -static"
  # Stage 95 runs under errexit: the expected trap must not end the run (it did, exit 132).
  # A fresh shell: errexit is ignored inside this block, which is the left side of ||.
  # shellcheck disable=SC2016 # expands in the child shell
  out="$(ROOT_DIR="$ROOT_DIR" bash -ec 'source "$ROOT_DIR/scripts/lib/env.sh"
    pass() { printf "ok    %s\n" "$1"; }; fail() { printf "FAIL  %s: %s\n" "$1" "$2"; }
    source "$ROOT_DIR/scripts/verify/sanitizers.sh"; check_cfi_canaries "$1" "$2"; echo survived' _ "$C" "$M" 2>&1)" || true
  assert_contains "$out" "ok    cfi canary vcall $M"
  assert_contains "$out" "survived"
  assert_contains "$(cat "$T/args.log")" "cfi-vcall.cpp"
  # The check passes nothing that did not trap with SIGILL before printing "reached".
  assert_contains "$(canaries "$ok" "$ok")" "FAIL  cfi canary icall $M: exit 0 (want 132, SIGILL), stdout [reached]"
  assert_contains "$(canaries 'kill -SEGV \$\$' "$ok")" "FAIL  cfi canary vcall $M: exit 139"
  assert_contains "$(canaries 'echo reached; kill -ILL \$\$' "$ok")" "FAIL  cfi canary icall $M"
  # Review focus 4: a canary that only "passes" because the program crashes anyway fails the control.
  out="$(canaries "$trapped" "$trapped")"
  assert_contains "$out" "ok    cfi canary icall $M"
  assert_contains "$out" "FAIL  cfi negative control $M: icall: exit 132"
  assert_contains "$(canaries "$trapped" 'exit 0')" "FAIL  cfi negative control $M: icall: exit 0, stdout []"
  # The cfi add-on skips the runtime-only and allocator checks.
  body="$(sed -n '/^run_cfi_addon_checks()/,/^}/p' "$ROOT_DIR/scripts/verify/sanitizers.sh")"
  for c in check_addon_layout check_sqlite_authorizer check_addon_clean check_addon_cmake check_addon_bitcode \
      check_cf_markers check_cfi_canaries check_addon_env; do
    assert_contains "$body" "$c" "cfi runs $c"
  done
  for c in check_sanitizer_trips check_addon_mimalloc check_addon_elidealloc check_rust_sanitizer; do
    assert_not_contains "$body" "$c" "cfi skips $c"
  done
  # shellcheck disable=SC2016 # literal source text
  assert_contains "$(sed -n '/^run_sanitizer_addon_checks()/,/^}/p' "$ROOT_DIR/scripts/verify/sanitizers.sh")" \
    'if san_is_cfi "$s"; then run_cfi_addon_checks "$tree/$TOOLCHAIN_NAME" "$t"; continue; fi'
  [ "$FAILURES" -eq 0 ]
) || _fail "cfi add-on verification tests (see above)"

# --- check_safestack: the fixture builds take the control-flow flag (#77) ----------------------
(
  VERIFY_FAILURES=0
  pass() { printf 'ok    %s\n' "$1"; }
  fail() { printf 'FAIL  %s: %s\n' "$1" "$2"; VERIFY_FAILURES=$((VERIFY_FAILURES + 1)); }
  # shellcheck source=scripts/verify/hardening.sh
  source "$ROOT_DIR/scripts/verify/hardening.sh"
  # shellcheck source=scripts/verify/sanitizers.sh
  source "$ROOT_DIR/scripts/verify/sanitizers.sh"
  S="$T/safestack-root"; mkdir -p "$S/bin"
  # A fake clang: the output is a script that exits 0 with -fsanitize=safe-stack, else prints the
  # canary text and exits 1; it carries a CF line only when compiled with -fcf-protection=full.
  cat > "$S/bin/$G-clang" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$(dirname "$0")/args.log"
out=""; body='echo "safestack: not applied"; exit 1'; cf=""
for a; do case "$a" in -fsanitize=safe-stack) body='exit 0' ;; -fcf-protection=full) cf="# CF" ;; esac; done
while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done
printf '#!/bin/sh\n%s\n%s\n' "$cf" "$body" > "$out"; chmod +x "$out"
SH
  # A readelf that reports the x86 property note for outputs carrying the CF line.
  # shellcheck disable=SC2016 # the fake's own variables
  printf '#!/bin/sh\nfor a; do f="$a"; done\ngrep -q "^# CF" "$f" && echo "    Properties:    x86 feature: IBT, SHSTK"\nexit 0\n' > "$S/bin/readelf"
  chmod +x "$S/bin/$G-clang" "$S/bin/readelf"
  export READELF="$S/bin/readelf"
  assert_eq "$(check_safestack "$S" $G)" "ok    safestack $G (main)"
  assert_eq "$(grep -c -- '-fcf-protection=full' "$S/bin/args.log")" "2" "both builds take the CF flag"
  assert_contains "$(head -1 "$S/bin/args.log")" "-fcf-protection=full -g -fsanitize=safe-stack"
  # A runtime link that clears the note fails (c).
  printf '#!/bin/sh\nexit 0\n' > "$S/bin/readelf"
  assert_contains "$(check_safestack "$S" $G relocated)" \
    "FAIL  safestack $G (relocated): linking the SafeStack runtime cleared the IBT SHSTK property note"
  [ "$FAILURES" -eq 0 ]
) || _fail "check_safestack tests (see above)"

# --- front-ends ----------------------------------------------------------------------------------
assert_eq "$(render_san_cfg $G msan | xargs)" "-fsanitize=memory -fsanitize-memory-track-origins -fno-omit-frame-pointer"
assert_eq "$(render_san_cfg $G cfi)" "-fsanitize=cfi
-flto=thin
-fvisibility=hidden
-fsanitize-cfi-icall-generalize-pointers"
assert_contains "$(render_san_wrapper $M cfi clang)" "cfi needs its add-on"
assert_contains "$(render_san_wrapper $M cfi clang)" "exit 2"
assert_contains "$(render_san_addon_cfg $M cfi)" "--sysroot=<CFGDIR>/../../../sysroot/$M+cfi"
assert_contains "$(render_san_addon_cfg $M cfi)" "-L<CFGDIR>/../../../lib/$M/cfi"
# a cfi link takes the base fat archives as native code: their bitcode is not split-LTO-unit
assert_eq "$(render_san_addon_cfg $M cfi | tail -n 1)" "-Wl,--no-fat-lto-objects"
assert_not_contains "$(render_san_addon_cfg $G asan)" "fat-lto-objects"
assert_not_contains "$(render_san_cfg $M cfi)" "-Wl," "the compile-time cfg carries no linker flag"
assert_contains "$(render_san_addon_cfg $G asan)" "--sysroot=<CFGDIR>/../../../sysroot/$G+asan"
assert_contains "$(render_san_addon_cfg $G asan)" "-isystem <CFGDIR>/../../../include/$G/asan/c++/v1"
assert_not_contains "$(render_san_addon_cfg $G msan)" "-isystem"
cm="$(render_san_toolchain_cmake $G tsan)"
assert_contains "$cm" "bin/$G-tsan-clang\""
assert_contains "$cm" "bin/$G-tsan-clang++\""
assert_contains "$cm" "if(EXISTS \"\${_ET_ROOT}/sysroot/$G+tsan/usr/lib\")"
assert_not_contains "$(render_san_toolchain_cmake arm64-apple-darwin asan)" "CMAKE_SYSROOT"
if command -v shellcheck >/dev/null 2>&1; then
  for s in asan msan cfi; do
    render_san_wrapper $G $s clang > "$T/w-$s.sh"
    assert_ok shellcheck -s sh "$T/w-$s.sh"
  done
fi

# wrappers in a prefix whose path has a space; fake clang echoes its argv
P="$T/pre fix"; mkdir -p "$P/bin"
printf '#!/bin/sh\necho "clang $*"\n' > "$P/bin/clang"; chmod +x "$P/bin/clang"
printf '#!/bin/sh\necho "clang++ $*"\n' > "$P/bin/clang++"; chmod +x "$P/bin/clang++"
install_frontends "$P"
Pr="$(cd "$P" && pwd -P)"
for f in $G-asan-clang $G-msan-clang++ $G-lsan-clang $M-ubsan-clang $G-cfi-clang $M-cfi-clang++; do assert_file "$P/bin/$f"; done
assert_file "$P/share/elide-toolchain/sanitizers/$M-cfi.cfg"
assert_file "$P/share/elide-toolchain/cmake/$M-cfi.cmake"
assert_fails test -e "$P/bin/$M-asan-clang"
# Without its add-on the cfi wrapper refuses (exit 2) and names the add-on.
"$P/bin/$M-cfi-clang" -c a.c > "$T/cfi.out" 2>&1; rc=$?
assert_eq "$rc" 2 "cfi wrapper exits 2 without its add-on"
assert_contains "$(cat "$T/cfi.out")" "add-on"
install_sanitizer_addon_frontends "$P" $M cfi
out="$("$P/bin/$M-cfi-clang" -c a.c)"
assert_contains "$out" "--config=$Pr/bin/../share/elide-toolchain/sanitizers/$M-cfi.cfg"
assert_contains "$out" "$M-cfi.addon.cfg"
# aarch64 and darwin bundles get no cfi front-end.
P2="$T/p2"; mkdir -p "$P2/bin"
ALL_TARGETS="aarch64-unknown-linux-musl aarch64-unknown-linux-gnu" install_frontends "$P2"
ALL_TARGETS="arm64-apple-darwin" install_frontends "$P2"
assert_eq "$(find "$P2" -name '*cfi*' | head -1)" "" "no cfi wrapper, cfg or cmake file on aarch64/darwin"
assert_file "$P/share/elide-toolchain/cmake/$G-asan.cmake"
out="$("$P/bin/$G-asan-clang" -c a.c)"
assert_contains "$out" "--config=$Pr/bin/../share/elide-toolchain/sanitizers/$G-asan.cfg"
assert_not_contains "$out" "addon.cfg" "no add-on layer before the add-on is installed"
assert_fails "$P/bin/$G-msan-clang" -c a.c
install_sanitizer_addon_frontends "$P" $G msan
out="$("$P/bin/$G-msan-clang" -c a.c)"
assert_contains "$out" "$G-msan.addon.cfg"
assert_contains "$out" "-c a.c"
assert_contains "$("$P/bin/$G-msan-clang++" -x c++ y.cc)" "clang++ --config="

# --- packaging metadata --------------------------------------------------------------------------
export BUILD_SANITIZER_VARIANTS=yes
assert_eq "$(addon_asset_name tsan)" "elide-toolchain-$TOOLCHAIN_VERSION-linux-amd64-sanitizer-tsan.tar.xz"
ap="$(addon_paths asan)"
assert_contains "$ap" "elide-toolchain/sysroot/$G+asan"
assert_contains "$ap" "elide-toolchain/lib/$G/asan"
assert_contains "$ap" "elide-toolchain/include/$G/asan"
assert_contains "$ap" "elide-toolchain/share/elide-toolchain/sanitizers/asan.addon.json"
assert_not_contains "$(addon_paths msan)" "include/"
acfi="$(addon_paths cfi)"
assert_contains "$acfi" "elide-toolchain/sysroot/$M+cfi"
assert_contains "$acfi" "elide-toolchain/sysroot/$G+cfi"
assert_contains "$acfi" "elide-toolchain/lib/$M/cfi"
assert_contains "$acfi" "elide-toolchain/share/elide-toolchain/sanitizers/$M-cfi.addon.cfg"
assert_contains "$acfi" "elide-toolchain/share/elide-toolchain/sanitizers/cfi.addon.json"
assert_not_contains "$acfi" "include/"
assert_eq "$(BUILD_SANITIZER_VARIANTS=no addon_excludes)" "" "no add-on paths without BUILD_SANITIZER_VARIANTS"
dupes="$(for s in asan tsan msan cfi; do addon_paths "$s"; done | sort | uniq -d)"
assert_eq "$dupes" "" "add-on path sets are disjoint"
assert_contains "$(addon_excludes | head -1)" "--exclude=elide-toolchain/"
assert_eq "$(addon_json msan | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["sanitizer"], d["version"]==sys.argv[1], d["triples"])' "$TOOLCHAIN_VERSION")" \
  "msan True ['$G']"
mj="$(sanitizer_manifest_json)"
assert_eq "$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["sanitizers"][sys.argv[2]]["addons"], d["sanitizers"][sys.argv[3]]["runtimes"], sorted(d["addons"]))' "$mj" $G $M)" \
  "['asan', 'tsan', 'msan', 'cfi'] ['ubsan'] ['asan', 'cfi', 'msan', 'tsan']"
assert_eq "$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["sanitizers"][sys.argv[2]])' "$mj" $M)" \
  "{'runtimes': ['ubsan'], 'addons': ['cfi']}" "cfi is an add-on, never a runtime"
assert_contains "$mj" '"cfi": "elide-toolchain-'
assert_eq "$(addon_json cfi | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["sanitizer"], d["triples"])')" \
  "cfi ['$M', '$G']"
assert_contains "$(BUILD_SANITIZER_VARIANTS=no sanitizer_manifest_json)" '"addons": {}'
assert_contains "$(SANITIZER_MANIFEST="$mj" ENABLED_COMPONENTS=zstd python3 "$ROOT_DIR/scripts/gen-manifest.py" manifest)" '"sanitizers"'

# prune keeps non-sanitizer runtimes and drops the ones the matrix does not ship
rd="$T/prune/lib/clang/$LLVM_MAJOR/lib/$M"; mkdir -p "$rd"
for r in builtins profile memprof asan lsan ubsan_standalone ubsan_minimal stats fuzzer dd; do : > "$rd/libclang_rt.$r.a"; done
: > "$rd/libclang_rt.ubsan_standalone.so"
prune_sanitizer_runtimes "$T/prune" $M
assert_eq "$(find "$rd" -type f -exec basename {} \; | sort | xargs)" "libclang_rt.builtins.a libclang_rt.memprof.a libclang_rt.profile.a libclang_rt.ubsan_minimal.a libclang_rt.ubsan_standalone.a"

# prune keeps the safestack runtime on gnu and drops it where the matrix does not ship it
rg="$T/prune-gnu/lib/clang/$LLVM_MAJOR/lib/$G"; mkdir -p "$rg"
for r in builtins safestack asan; do : > "$rg/libclang_rt.$r.a"; done
prune_sanitizer_runtimes "$T/prune-gnu" $G
assert_eq "$(find "$rg" -type f -exec basename {} \; | sort | xargs)" "libclang_rt.asan.a libclang_rt.builtins.a libclang_rt.safestack.a"
rm -f "$rd"/*; : > "$rd/libclang_rt.safestack.a"
prune_sanitizer_runtimes "$T/prune" $M
assert_eq "$(find "$rd" -type f | wc -l | tr -d ' ')" "0" "musl ships no safestack runtime"

rm -rf "$T"
finish
