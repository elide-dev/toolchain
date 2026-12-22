# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Bundle verification (spec §6). Operates on an extracted bundle ROOT, never on the build tree.

VERIFY_FAILURES=0
pass() { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$1" "$2"; VERIFY_FAILURES=$((VERIFY_FAILURES + 1)); }

# Propeller, DeduBB, MemProf and libelidealloc-shim checks (run_feature_checks).
# shellcheck source=scripts/verify/checks-pgo.sh
source "$ROOT_DIR/scripts/verify/checks-pgo.sh"

smoke_dir() { printf '%s/smoke/%s\n' "$VERIFY_DIR" "$1"; }

# shellcheck source=scripts/verify/sanitizers.sh
source "$ROOT_DIR/scripts/verify/sanitizers.sh"

# Control-flow marker scan (check_cf_markers).
# shellcheck source=scripts/verify/hardening.sh
source "$ROOT_DIR/scripts/verify/hardening.sh"

# check_smoke ROOT TRIPLE — C and C++ hello-worlds compile, link and run (musl: fully static).
check_smoke() {
  local root="$1" t="$2" d static=() name="smoke $2${3:+ ($3)}"
  d="$(smoke_dir "$t")${3:+-$3}"
  mkdir -p "$d"
  if [ "$(triple_libc "$t")" = musl ]; then static=(-static); fi
  if ! "$root/bin/$t-clang" "${static[@]}" "$ROOT_DIR/tests/fixtures/hello.c" -o "$d/hello-c" 2>"$d/err"; then
    fail "$name" "C compile: $(head -3 "$d/err")"; return
  fi
  if ! "$root/bin/$t-clang++" "${static[@]}" "$ROOT_DIR/tests/fixtures/hello.cpp" -o "$d/hello-cxx" 2>"$d/err"; then
    fail "$name" "C++ compile: $(head -3 "$d/err")"; return
  fi
  if [ "$("$d/hello-c")" != "hello from elide-toolchain" ] || [ "$("$d/hello-cxx")" != "hello from elide-toolchain" ]; then
    fail "$name" "programs did not print the expected output"; return
  fi
  if [ "$(triple_libc "$t")" = musl ] && [ -n "$(interp_of "$d/hello-c")" ]; then
    fail "$name" "musl output is not static"; return
  fi
  pass "$name"
}

check_werror() {
  local root="$1" t="$2" tmp
  tmp="$(mktemp -d)"
  if "$root/bin/$t-clang" -Werror -c "$ROOT_DIR/tests/fixtures/hello.c" -o "$tmp/h.o" 2>"$tmp/err"; then
    pass "werror $t"
  else
    fail "werror $t" "$(head -3 "$tmp/err")"
  fi
  rm -rf "$tmp"
}

check_components() {
  local root="$1" t="$2" c link defs=() libs=() more=() static=() tmp
  for c in $(enabled_components); do
    link="$(component_link "$c")"
    [ -n "$link" ] || continue
    defs+=("-D${link%%|*}")
    read -r -a more <<< "${link#*|}"
    libs+=("${more[@]}")
  done
  # musl: -lmimalloc is the empty stub, the mi_* API comes from libc.a.
  defs+=(-DHAVE_MIMALLOC); libs+=(-lmimalloc)
  if [ "$(triple_libc "$t")" = musl ]; then static=(-static); fi
  if [ "$(triple_os "$t")" = linux ]; then
    local i
    for i in "${!libs[@]}"; do
      case "${libs[$i]}" in -lssl) libs[i]=-l:libssl.a ;; -lcrypto) libs[i]=-l:libcrypto.a ;; esac
    done
  fi
  tmp="$(mktemp -d)"
  if "$root/bin/$t-clang" "${defs[@]}" -c "$ROOT_DIR/tests/fixtures/components.c" -o "$tmp/c.o" 2>"$tmp/err" \
    && "$root/bin/$t-clang++" "${static[@]}" "$tmp/c.o" "${libs[@]}" -lpthread -o "$tmp/c" 2>>"$tmp/err" \
    && "$tmp/c" >/dev/null 2>>"$tmp/err"; then
    pass "components $t"
  else
    fail "components $t" "$(head -5 "$tmp/err")"
  fi
  rm -rf "$tmp"
  if component_enabled aws-lc; then
    local bindings="$root/sysroot/$t/usr/share/aws-lc-rust" file
    for file in CMakeLists.txt rust_bindings.cmake rust_wrapper.h.in LICENSE; do
      [ -s "$bindings/$file" ] || fail "AWS-LC binding generator $t" "missing $file"
    done
  fi
  check_sqlite_authorizer "$root" "$t"
  if component_enabled sqlite3elide && [ "$(triple_os "$t")" = linux ]; then
    check_sqlite_sections "$root" "$t"
  fi
  case " ${defs[*]} " in *" -DHAVE_CRYPTO "*) [ "$(triple_os "$t")" = linux ] && check_components_shared "$root" "$t" ;; esac
  if [ "$(triple_os "$t")" = linux ]; then check_components_pic "$root" "$t"; fi
  return 0
}

# Inspect native ELF sections in the base fat archive. Darwin and CFI use pure bitcode.
check_sqlite_sections() {
  local name="sqlite3elide sections $2" sections
  if ! sections="$("$1/bin/llvm-readelf" -SW "$1/sysroot/$2/usr/lib/libsqlite3elide.a" 2>&1)"; then
    fail "$name" "cannot read libsqlite3elide.a"; return
  fi
  # AArch64 can merge private globals such as sqlite3Config into .L_MergedGlobals.
  # Probe public symbols for code, read-only data and writable zero-initialized data.
  local section
  for section in .text.sqlite3_open_v2 .rodata.sqlite3_version .bss.sqlite3_temp_directory; do
    if ! grep -Fq " $section " <<< "$sections"; then
      fail "$name" "missing separate $section section"; return
    fi
  done
  pass "$name"
}

# PR #17: both authorizer entry points and their declarations must ship together.
# Also called with the add-on sysroot suffix, where the archive is independently built.
check_sqlite_authorizer() {
  component_enabled sqlite3elide || return 0
  local root="$1" prefix="$1/sysroot/$2/usr" symbols symbol
  local name="sqlite3elide authorizer $2"
  if ! symbols="$("$root/bin/llvm-nm" --defined-only --extern-only --just-symbol-name \
      "$prefix/lib/libsqlite3elide.a" 2>/dev/null)"; then
    fail "$name" "cannot read libsqlite3elide.a"; return
  fi
  for symbol in sqlite_set_1authorizer sqlite_clear_1authorizer; do
    # Mach-O prefixes C symbols with an underscore.
    if ! grep -Fx -e "$symbol" -e "_$symbol" <<< "$symbols" >/dev/null; then
      fail "$name" "missing exported $symbol"; return
    fi
    if ! grep -w "$symbol" "$prefix/include/sqlite3jni.h" >/dev/null; then
      fail "$name" "missing declaration for $symbol"; return
    fi
  done
  pass "$name"
}

# check_components_pic ROOT TRIPLE — each component's primary archive links whole into a shared object,
# as machine code and through its bitcode (--fat-lto-objects, as cross-language LTO links do).
check_components_pic() {
  local root="$1" t="$2" prefix="$1/sysroot/$2/usr" c a lib mode tmp bad=""
  tmp="$(mktemp -d)"
  if ! "$root/bin/$t-clang" -fPIC -flto=thin -c "$ROOT_DIR/tests/fixtures/shared-tls.c" \
      -o "$tmp/tls.o" 2>"$tmp/err"; then
    fail "components pic $t" "TLS fixture: $(head -3 "$tmp/err")"
    rm -rf "$tmp"
    return
  fi
  for c in $(enabled_components); do
    lib=""
    for a in $(tr '|' ' ' <<< "$(component_artifact "$c")"); do
      if [ -f "$prefix/$a" ]; then lib="$prefix/$a"; break; fi
    done
    if [ -z "$lib" ]; then
      bad="$bad $c: missing archive;"
      continue
    fi
    for mode in "" -Wl,--fat-lto-objects; do
      # shellcheck disable=SC2086
      if ! "$root/bin/$t-clang" -shared -nostdlib $mode -o "$tmp/pic.so" -Wl,--unresolved-symbols=ignore-all \
          "$tmp/tls.o" -Wl,--whole-archive "$lib" -Wl,--no-whole-archive 2>"$tmp/err"; then
        bad="$bad $c${mode:+ (bitcode)}: $(grep -m1 error "$tmp/err")"
      fi
    done
  done
  rm -rf "$tmp"
  if [ -n "$bad" ]; then fail "components pic $t" "${bad# }"; else pass "components pic $t"; fi
}

# nm_class ROOT FILE SYM — llvm-nm class of SYM in FILE (T global, t local), empty if absent.
# Captures nm's output first: an early-exiting reader would SIGPIPE nm and, under pipefail, abort verify.
nm_class() {
  local out
  out="$("$1/bin/llvm-nm" --defined-only "$2" 2>/dev/null || true)"
  awk -v s="$3" '$3==s && !f {print $2; f=1}' <<< "$out"
}

# main_calls ROOT FILE SYM — "yes" if main's disassembly in FILE references SYM.
main_calls() {
  local out
  out="$("$1/bin/llvm-objdump" -d --disassemble-symbols=main "$2" 2>/dev/null || true)"
  case $out in *"<$3>"*|*"<$3@"*) echo yes ;; *) echo no ;; esac
}

# check_fat_lto ROOT TRIPLE — issue #13: a plain `-flto=thin` link through the bundle clang uses the
# bitcode of the shipped fat archives, asserted as cross-module optimization rather than a link:
# libzstd.a's ZSTD_versionNumber is inlined into main (no call left), and ZSTD_versionString, unused
# in the same archive member, is internalized and dropped. (ThinLTO keeps the inlined callee itself
# as a global: other modules referenced it.) -fno-fat-lto-objects and non-LTO links use the
# archive's native code: main calls ZSTD_versionNumber and ZSTD_versionString stays global.
check_fat_lto() {
  local root="$1" t="$2" tmp static=() mode bad="" cflags driver calls vs
  if ! component_enabled zstd; then warn "zstd disabled; skipping fat LTO $t"; return; fi
  if [ "$(triple_libc "$t")" = musl ]; then static=(-static); fi
  tmp="$(mktemp -d)"
  # Same flags as the components (ISA, branch protection), so the callee is inline-compatible.
  read -r -a cflags <<< "$(target_cflags "$t")"
  if ! "$root/bin/$t-clang" "${cflags[@]}" -c "$ROOT_DIR/tests/fixtures/fat-lto.c" -o "$tmp/f.o" 2>"$tmp/err"; then
    fail "fat LTO $t" "fixture: $(head -3 "$tmp/err")"; rm -rf "$tmp"; return
  fi
  driver="$("$root/bin/$t-clang" "${static[@]}" -flto=thin -### "$tmp/f.o" -o "$tmp/x" 2>&1 || true)"
  case $driver in
    *'"--fat-lto-objects"'*) ;;
    *) bad="$bad -flto=thin link does not pass --fat-lto-objects;" ;;
  esac
  for mode in lto nofat nolto; do
    local args=()
    case $mode in
      lto) args=(-flto=thin -O2) ;;
      nofat) args=(-flto=thin -O2 -fno-fat-lto-objects) ;;
      nolto) args=(-fno-lto) ;;
    esac
    if ! "$root/bin/$t-clang" "${static[@]}" "${args[@]}" "$tmp/f.o" -lzstd -o "$tmp/$mode" 2>"$tmp/err"; then
      bad="$bad $mode: $(grep -m1 -E 'error|undefined' "$tmp/err" || head -1 "$tmp/err");"; continue
    fi
    if ! "$tmp/$mode"; then bad="$bad $mode: program failed;"; continue; fi
    calls="$(main_calls "$root" "$tmp/$mode" ZSTD_versionNumber)"
    vs="$(nm_class "$root" "$tmp/$mode" ZSTD_versionString)"
    case $mode in
      lto)
        [ "$calls" = no ] || bad="$bad lto: main still calls ZSTD_versionNumber (libzstd.a bitcode not inlined);"
        [ -z "$vs" ] || bad="$bad lto: unused ZSTD_versionString kept (nm: $vs), libzstd.a bitcode not in the LTO link;" ;;
      *)
        [ "$calls" = yes ] || bad="$bad $mode: main does not call the archive's native ZSTD_versionNumber;"
        [ "$vs" = T ] || bad="$bad $mode: want the archive's native ZSTD_versionString (nm: ${vs:-absent});" ;;
    esac
  done
  rm -rf "$tmp"
  if [ -n "$bad" ]; then fail "fat LTO $t" "${bad# }"; else pass "fat LTO $t"; fi
  check_fat_lto_rust "$root" "$t"
  check_distributed_thinlto "$root" "$t"
}

check_distributed_thinlto() {
  local logf name="distributed ThinLTO $2"
  logf="$(mktemp)"
  if bash "$ROOT_DIR/scripts/verify/distributed-thinlto.sh" "$1" "$2" >"$logf" 2>&1; then
    pass "$name"
  else
    fail "$name" "$(tail -8 "$logf")"
  fi
  rm -f "$logf"
}

# check_fat_lto_rust ROOT TRIPLE — the Rust leg of check_fat_lto (needs rustc LLVM <= the bundle's).
# rustc's IR targets a different CPU than the components, so inlining is not expected; the marker is
# libzstd.a's unused ZSTD_versionString: dropped when the member's bitcode joins the LTO link, kept
# (-C link-dead-code: no --gc-sections) when lld takes the native code. Both links run.
check_fat_lto_rust() {
  local root="$1" t="$2" rt rmajor tmp vs rflags rf=() nofat=() extra=() w bad="" rust_bin="$1/rust/bin"
  rt="$(rust_triple "$t")"
  rmajor="$("$rust_bin/rustc" -vV 2>/dev/null | sed -n 's/^LLVM version: \([0-9]*\).*/\1/p' || true)"
  if [ -z "$rmajor" ] || [ "$rmajor" -gt "${LLVM_VERSION%%.*}" ]; then
    fail "fat LTO rust $t" "bundled rustc's LLVM ${rmajor:-?} is newer than the bundle's ${LLVM_VERSION%%.*}"; return
  fi
  rflags="$("$root/bin/elide-toolchain" flags --target "$t" lto --format json 2>/dev/null \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["ELIDE_RUSTFLAGS"])' || true)"
  read -r -a rf <<< "$rflags"
  case " ${rf[*]} " in
    *" -Clink-arg=-Wl,--fat-lto-objects "*) ;;
    *) fail "fat LTO rust $t" "elide-toolchain flags lto: no -Clink-arg=-Wl,--fat-lto-objects in '$rflags'"; return ;;
  esac
  for w in "${rf[@]}"; do [ "$w" = -Clink-arg=-Wl,--fat-lto-objects ] || nofat+=("$w"); done
  if [ "$(triple_libc "$t")" = musl ]; then extra=(-C target-feature=+crt-static); fi
  tmp="$(mktemp -d)"
  for w in lto nofat; do
    local flags=()
    if [ "$w" = lto ]; then flags=("${rf[@]}"); else flags=("${nofat[@]}"); fi
    if ! "$rust_bin/rustc" --target "$rt" "${extra[@]}" "${flags[@]}" -C opt-level=2 -C link-dead-code -C link-arg=-lzstd \
        "$ROOT_DIR/tests/fixtures/fat-lto.rs" -o "$tmp/$w" 2>"$tmp/err"; then
      bad="$bad $w: $(grep -m2 -E 'error|undefined' "$tmp/err" | tr '\n' ' ' || true);"; continue
    fi
    if ! "$tmp/$w"; then bad="$bad $w: program failed;"; continue; fi
    vs="$(nm_class "$root" "$tmp/$w" ZSTD_versionString)"
    case $w in
      lto) [ -z "$vs" ] || bad="$bad lto: unused ZSTD_versionString kept (nm: $vs), libzstd.a bitcode not in the LTO link;" ;;
      nofat) [ "$vs" = T ] || bad="$bad control without --fat-lto-objects: want native ZSTD_versionString (nm: ${vs:-absent});" ;;
    esac
  done
  rm -rf "$tmp"
  if [ -n "$bad" ]; then fail "fat LTO rust $t" "${bad# }"; else pass "fat LTO rust $t"; fi
}

# check_components_shared ROOT TRIPLE — R23: ACCP/JNI link libssl.a/libcrypto.a into a -shared
# object. The link must succeed with -z defs (every symbol resolved against libc), and on gnu
# the result must stay within the glibc floor.
check_components_shared() {
  local root="$1" t="$2" tmp v
  tmp="$(mktemp -d)"
  if ! "$root/bin/$t-clang" -shared -fPIC "$ROOT_DIR/tests/fixtures/shared-crypto.c" -o "$tmp/libshared.so" \
      -Wl,-z,defs -l:libssl.a -l:libcrypto.a 2>"$tmp/err"; then
    fail "components shared $t" "$(head -5 "$tmp/err")"; rm -rf "$tmp"; return
  fi
  if [ "$(triple_libc "$t")" = gnu ]; then
    v="$(glibc_floor_violations "$tmp/libshared.so")"
    if [ -n "$v" ]; then fail "components shared $t" "$(head -5 <<< "$v")"; rm -rf "$tmp"; return; fi
  fi
  rm -rf "$tmp"
  pass "components shared $t"
}

# check_glibc_floor ROOT TRIPLE — shipped tools, gnu-sysroot shared objects (excluding glibc's
# own files) and smoke outputs need nothing newer than GLIBC_FLOOR, and no libstdc++/libgcc_s.
check_glibc_floor() {
  local root="$1" t="$2" f rel v out="" sysroot
  sysroot="$root/sysroot/$t"
  while IFS= read -r f; do
    is_elf "$f" || continue
    rel="${f#"$sysroot"/}"
    if [ "$f" != "$rel" ] && grep -qxF "$rel" "$OUT_DIR/glibc-files.txt"; then continue; fi
    v="$(glibc_floor_violations "$f")"
    [ -z "$v" ] || out="$out$v"$'\n'
    case " $(needed_libs "$f" | xargs) " in
      *" libstdc++"*|*" libgcc_s"*) out="$out$f: needs libstdc++/libgcc_s"$'\n' ;;
    esac
  done < <(find "$root/bin" "$root/lib" "$sysroot/usr/lib" "$(smoke_dir "$t")" -type f \( -perm -u+x -o -name '*.so*' \) 2>/dev/null)
  if [ -z "$out" ]; then pass "glibc floor $t"; else fail "glibc floor $t" "$(printf '%s' "$out" | head -10)"; fi
}

check_interp() {
  local t="$2" want got
  want="/$(glibc_loader "$(triple_cpu "$t")")"
  got="$(interp_of "$(smoke_dir "$t")/hello-c")"
  if [ "$got" = "$want" ]; then pass "interp $t"; else fail "interp $t" "PT_INTERP $got, want $want"; fi
}

check_musl_libc() {
  local root="$1" t="$2" lib tmp member sections
  lib="$root/sysroot/$t/usr/lib/libc.a"
  tmp="$(mktemp -d)"
  member="$("$root/bin/llvm-ar" t "$lib" 2>/dev/null || true)"
  member="$(grep -m1 '^printf\.' <<< "$member" || true)"
  [ -n "$member" ] || { fail "musl libc $t" "no printf member in $lib"; rm -rf "$tmp"; return; }
  (cd "$tmp" || exit 1; "$root/bin/llvm-ar" x "$lib" "$member")
  sections="$("$root/bin/llvm-readelf" -S "$tmp/$member")"
  if is_yes "$MUSL_USE_LTO"; then
    case "$sections" in *.llvm.lto*) ;; *) fail "musl libc $t" "no .llvm.lto section in $member"; rm -rf "$tmp"; return ;; esac
    "$root/bin/llvm-objcopy" --dump-section ".llvm.lto=$tmp/bc" "$tmp/$member" "$tmp/discard.o"
    "$root/bin/llvm-dis" "$tmp/bc" -o "$tmp/bc.ll" 2>/dev/null || true
    if ! grep -qF "target triple = \"$t\"" "$tmp/bc.ll" 2>/dev/null; then
      fail "musl libc $t" "bitcode triple is not $t"; rm -rf "$tmp"; return
    fi
  fi
  local textsz syms
  textsz="$("$root/bin/llvm-size" "$tmp/$member" 2>/dev/null | awk 'NR==2{print $1}')"
  syms="$("$root/bin/llvm-nm" --defined-only "$tmp/$member" 2>/dev/null | awk '$2=="T"' | head -1)"
  if [ "${textsz:-0}" -le 0 ] 2>/dev/null && [ -z "$syms" ]; then
    fail "musl libc $t" "no native code (empty .text, no T symbols) in $member"; rm -rf "$tmp"; return
  fi
  if ! "$root/bin/$t-clang" -static -fno-lto "$ROOT_DIR/tests/fixtures/hello.c" -o "$tmp/h" 2>/dev/null || ! "$tmp/h" >/dev/null; then
    fail "musl libc $t" "non-LTO static link failed"; rm -rf "$tmp"; return
  fi
  rm -rf "$tmp"
  pass "musl libc $t"
}

check_shims() {
  local root="$1" t="$2" p tmp
  p="$(musl_gcc_prefix "$t")"
  tmp="$(mktemp -d)"
  if "$root/bin/$p-gcc" -static "$ROOT_DIR/tests/fixtures/hello.c" -o "$tmp/h" 2>"$tmp/err" && "$tmp/h" >/dev/null; then
    pass "gcc shims $t"
  else
    fail "gcc shims $t" "$(head -3 "$tmp/err")"
  fi
  rm -rf "$tmp"
}

# check_containers ROOT — gnu output and the shipped clang run on glibc-floor-era distros.
check_containers() {
  local root="$1" gnu musl image cmd
  gnu="$(bundle_triple_for_libc gnu)"
  musl="$(bundle_triple_for_libc musl)"
  if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
    if is_yes "$REQUIRE_CONTAINER_CHECKS"; then fail "containers" "docker unavailable"; else warn "docker unavailable; skipping container checks"; fi
    return
  fi
  cmd="/smoke-gnu/hello-c && /smoke-gnu/hello-cxx && /smoke-musl/hello-c && /tc/bin/clang --version >/dev/null \
    && /tc/bin/clangd --version >/dev/null \
    && /tc/bin/bmake -V MAKE_VERSION >/dev/null \
    && /tc/bin/ninja --version >/dev/null \
    && /tc/bin/pkgconf --version >/dev/null \
    && /tc/bin/$gnu-clang /src/hello.c -o /tmp/h && /tmp/h"
  if [ -x "$root/bin/flang" ]; then
    cmd="$cmd && /smoke-gnu/hello-fortran && /tc/bin/flang --version >/dev/null \
      && /tc/bin/flang /src/hello.f90 -o /tmp/hf && /tmp/hf"
  fi
  for image in centos:7 amazonlinux:2 ubuntu:20.04; do
    if docker run --rm -v "$root:/tc:ro" -v "$(smoke_dir "$gnu"):/smoke-gnu:ro" -v "$(smoke_dir "$musl"):/smoke-musl:ro" \
        -v "$ROOT_DIR/tests/fixtures:/src:ro" "$image" sh -c "$cmd" >/dev/null 2>"$VERIFY_DIR/docker.err"; then
      pass "container $image"
    else
      fail "container $image" "$(tail -3 "$VERIFY_DIR/docker.err")"
    fi
  done
}

# bitcode_producer BCANALYZER FILE — producer string of an LLVM bitcode file (e.g. LLVM23.1.2), or empty.
bitcode_producer() {
  local dump
  dump="$("$1" --dump "$2" 2>/dev/null || true)"
  dump="$(sed -n "s/.*IDENTIFICATION.*//; s/.*STRING.*'\(LLVM[0-9.]*\)'.*/\1/p" <<< "$dump")"
  printf '%s\n' "${dump%%$'\n'*}"
}

# musl_asm_stems ARCH — basenames (no extension) of musl's hand-written assembly sources for
# ARCH (musl/src/*/ARCH/*.s|*.S); musl names their objects <stem>.lo in libc.a.
musl_asm_stems() {
  local f
  while IFS= read -r f; do
    f="${f##*/}"; printf '%s\n' "${f%.*}"
  done < <(find "$ROOT_DIR/musl/src" -path "*/$1/*" \( -name '*.s' -o -name '*.S' \) -type f 2>/dev/null)
}

# check_bitcode ROOT TRIPLE — every member of every shipped static archive carries LLVM bitcode
# whose producer major is LLVM_MAJOR (spec §3.3a). Members are checked per occurrence (musl's
# libc.a holds two clone.lo: src/linux/clone.c and src/thread/<arch>/clone.s), extracting
# duplicates one at a time with `llvm-ar xN`.
#
# Exempt: compiler-rt (lib/clang/**, never scanned); on gnu only, glibc's own archives (listed in
# glibc-files.txt, plus the two stage 20 rebuilds from glibc's sources, glibc_crt_files); musl's bare 8-byte `!<arch>\n` stub archives; and hand-written assembly,
# which has no IR. A member is assembly when BOTH hold:
#   (a) what it is: a native ELF object with no .llvm.lto section and no .comment section.
#       clang's code generator records llvm.ident in .comment for every C/C++ translation unit
#       (fat-LTO or native), while its integrated assembler writes none for .s/.S input, so a
#       compiled-but-native member still fails. Mach-O objects carry no ident, so (a) is
#       "native Mach-O" there.
#   (b) where it came from: CMake objects are named after their source (*.S.o, *.s.o, *.asm.o);
#       musl libc.a objects (<stem>.lo) whose stem is a musl/src/*/<arch>/*.s|*.S source.
check_bitcode() {
  local root="$1" t="$2" a rel tmp m kind bad="" bc producer checked nonasm n sections names name k
  local libc asm_stems="" fmt
  local -A total seen
  libc="$(triple_libc "$t")"
  if [ "$libc" = musl ]; then asm_stems="$(musl_asm_stems "$(triple_cpu "$t")")"; fi
  tmp="$(mktemp -d)"
  printf '!<arch>\n' > "$tmp/empty.a"
  while IFS= read -r a; do
    rel="${a#"$root/sysroot/$t"/}"
    if [ "$libc" = gnu ] && [ "$a" != "$rel" ] && grep -qxF "$rel" "$OUT_DIR/glibc-files.txt"; then continue; fi
    # The rebuilt glibc archives (libc_nonshared.a, libpthread_nonshared.a) are native by design.
    if [ "$libc" = gnu ] && [ "$a" != "$rel" ] && glibc_crt_files "$(triple_cpu "$t")" | sed 's#^#usr/lib/#' | grep -qxF "$rel"; then continue; fi
    # musl ships bare-header stub archives (libm.a, libpthread.a, ...): exactly "!<arch>\n".
    if cmp -s "$a" "$tmp/empty.a"; then continue; fi
    if ! names="$("$root/bin/llvm-ar" t "$a" 2>/dev/null)"; then bad="$bad$a: cannot list members"$'\n'; continue; fi
    rm -rf "$tmp/x" "$tmp/dup"; mkdir -p "$tmp/x" "$tmp/dup"
    if ! (cd "$tmp/x" || exit 1; "$root/bin/llvm-ar" x "$a"); then bad="$bad$a: cannot extract"$'\n'; continue; fi
    total=(); seen=()
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      total[$name]=$(( ${total[$name]:-0} + 1 ))
    done <<< "$names"
    checked=0; nonasm=0; n=0
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      n=$((n + 1))
      seen[$name]=$(( ${seen[$name]:-0} + 1 ))
      k="${seen[$name]}"
      if [ "${total[$name]}" -eq 1 ]; then
        m="$tmp/x/$name"
      else
        mkdir -p "$tmp/dup/$n"
        if ! (cd "$tmp/dup/$n" || exit 1; "$root/bin/llvm-ar" xN "$k" "$a" "$name"); then
          bad="$bad$a($name#$k): cannot extract"$'\n'; continue
        fi
        m="$tmp/dup/$n/$name"
      fi
      [ -f "$m" ] || { bad="$bad$a($name#$k): member not extracted"$'\n'; continue; }
      kind="$(head -c 4 "$m" | od -An -tx1 | tr -d ' \n')"
      bc=""; fmt=""; sections=""
      case "$kind" in
        4243c0de|dec0170b)   # raw bitcode, or the Mach-O bitcode wrapper (bcanalyzer reads both)
          # ELF targets ship fat objects so non-LTO links work; only darwin may be pure bitcode,
          # and the cfi add-on (BITCODE_ALLOW_PURE=yes from check_addon_bitcode), which needs LTO.
          if [ "$(triple_os "$t")" = linux ] && ! is_yes "${BITCODE_ALLOW_PURE:-no}"; then
            bad="$bad$a($name#$k): pure bitcode, want a fat object (-ffat-lto-objects)"$'\n'; continue
          fi
          bc="$m" ;;
        7f454c46)
          fmt=elf
          sections="$("$root/bin/llvm-readelf" -S "$m" 2>/dev/null || true)"
          if grep -qF '.llvm.lto' <<< "$sections"; then
            rm -f "$tmp/fat.bc"
            if "$root/bin/llvm-objcopy" --dump-section ".llvm.lto=$tmp/fat.bc" "$m" "$tmp/discard.o" 2>/dev/null && [ -s "$tmp/fat.bc" ]; then
              bc="$tmp/fat.bc"
            else
              bad="$bad$a($name#$k): cannot dump .llvm.lto section"$'\n'; continue
            fi
          fi ;;
        cffaedfe|cefaedfe|feedface|feedfacf|cafebabe) fmt=macho ;;
        *) bad="$bad$a($name#$k): not an object (magic $kind)"$'\n'; continue ;;
      esac
      if [ -z "$bc" ]; then
        if is_asm_member "$fmt" "$name" "$sections" "$rel" "$asm_stems"; then continue; fi
        nonasm=$((nonasm + 1))
        bad="$bad$a($name#$k): native code only, no bitcode"$'\n'; continue
      fi
      nonasm=$((nonasm + 1)); checked=$((checked + 1))
      producer="$(bitcode_producer "$root/bin/llvm-bcanalyzer" "$bc")"
      producer="${producer#LLVM}"
      if [ "${producer%%.*}" != "$LLVM_MAJOR" ]; then
        bad="$bad$a($name#$k): bitcode producer 'LLVM$producer', want LLVM$LLVM_MAJOR.x"$'\n'
      fi
    done <<< "$names"
    if [ "$checked" -eq 0 ] && { [ "$nonasm" -gt 0 ] || [ "$n" -eq 0 ]; }; then
      bad="$bad$a: no member checked (empty archive or no bitcode)"$'\n'
    fi
  done < <(find "$root/sysroot/$t/usr/lib" "$root/lib/$t" -name '*.a' -type f 2>/dev/null | sort)
  rm -rf "$tmp"
  if [ -z "$bad" ]; then pass "bitcode $t"; else fail "bitcode $t" "$(printf '%s' "$bad" | head -10)"; fi
}

# is_asm_member FORMAT NAME SECTIONS ARCHIVE_REL MUSL_ASM_STEMS — see check_bitcode, (a) and (b).
is_asm_member() {
  local fmt="$1" name="$2" sections="$3" rel="$4" stems="$5" stem
  case "$fmt" in
    elf) if grep -qE '[[:space:]]\.comment[[:space:]]' <<< "$sections"; then return 1; fi ;;
    macho) ;;
    *) return 1 ;;
  esac
  case "$name" in
    *.S.o|*.s.o|*.asm.o) return 0 ;;
    *.lo|*.o)
      [ "$rel" = usr/lib/libc.a ] && [ -n "$stems" ] || return 1
      stem="${name%.*}"
      grep -qxF "$stem" <<< "$stems" ;;
    *) return 1 ;;
  esac
}

check_macos_minos() {
  local root="$1" t="$2" f minos out=""
  while IFS= read -r f; do
    case "$(file -b "$f" 2>/dev/null || true)" in *Mach-O*) ;; *) continue ;; esac
    if ! command -v vtool >/dev/null 2>&1; then out="${out}vtool not available, cannot read minos of $f"$'\n'; continue; fi
    minos="$(vtool -show-build "$f" 2>/dev/null | awk '/minos/ && !m {m = $2} END {print m}')"
    if [ -z "$minos" ]; then out="$out$f: no minos reported by vtool"$'\n'; continue; fi
    if version_lt "$MACOS_MIN" "$minos"; then out="$out$f: minos $minos"$'\n'; fi
  done < <(find "$root/bin" "$(smoke_dir "$t")" -type f -perm -u+x)
  if [ -z "$out" ]; then pass "macos minos $t"; else fail "macos minos $t" "$(printf '%s' "$out" | head -5)"; fi
}

check_darwin_dylibs() {
  local root="$1" f bad="" libs lib
  while IFS= read -r f; do
    case "$(file -b "$f" 2>/dev/null || true)" in *Mach-O*) ;; *) continue ;; esac
    libs="$(otool -L "$f" 2>/dev/null || true)"
    while read -r lib _; do
      case "$lib" in ''|"$f:"|/usr/lib/*|/System/*|@rpath/*|@loader_path/*|@executable_path/*) ;; *) bad="$bad$f: $lib"$'\n' ;; esac
    done <<< "$libs"
  done < <(find "$root/bin" -type f -perm -u+x)
  if [ -z "$bad" ]; then pass "darwin dylibs"; else fail "darwin dylibs" "$(printf '%s' "$bad" | head -5)"; fi
}

check_no_build_paths() {
  local root="$1" leaks abs
  leaks="$(grep -rIlF "$ROOT_DIR" "$root" 2>/dev/null | head -5 || true)"
  abs="$(find "$root" -type l -lname '/*' 2>/dev/null || true)"
  abs="$(head -5 <<< "$abs")"
  if [ -n "$leaks" ]; then fail "no build paths" "text files mention $ROOT_DIR: $leaks"
  elif [ -n "$abs" ]; then fail "no build paths" "absolute symlinks: $abs"
  else pass "no build paths"; fi
}

# check_manifest ROOT — manifest.json and `elide-toolchain version` report TOOLCHAIN_VERSION, the
# manifest's llvmMajor is LLVM_MAJOR, and every submodule's recorded revision is its versions.env
# *_REV pin.
check_manifest() {
  local root="$1" problems
  problems="$(python3 - "$root/share/elide-toolchain/manifest.json" "$ROOT_DIR" "$TOOLCHAIN_VERSION" "$LLVM_MAJOR" <<'PY' 2>&1 || true
import json, os, re, subprocess, sys
path, root, version, llvm_major = sys.argv[1:]
try:
    m = json.load(open(path))
except Exception as e:  # noqa: BLE001
    print(f"cannot read {path}: {e}"); sys.exit(0)
env = {}
for line in open(os.path.join(root, "versions.env")):
    k = re.match(r"^([A-Z0-9_]+)=([^\s#]*)", line.strip())
    if k:
        env[k.group(1)] = k.group(2).strip("\"'")
if m.get("version") != version:
    print(f"version {m.get('version')!r}, want {version!r}")
if str(m.get("llvmMajor")) != llvm_major:
    print(f"llvmMajor {m.get('llvmMajor')!r}, want {llvm_major!r}")
out = subprocess.run(["git", "config", "-f", os.path.join(root, ".gitmodules"), "--get-regexp", r"^submodule\..*\.path$"],
                     capture_output=True, text=True, check=True).stdout
for sub in (line.split(None, 1)[1] for line in out.splitlines()):
    if sub == "safe-c":  # the Safe C add-on's source, not a bundle component (gen-manifest.py)
        continue
    want = env.get(sub.upper().replace("-", "_") + "_REV", "")
    got = m.get("components", {}).get(sub, {}).get("revision", "")
    if not want or got != want:
        print(f"{sub}: revision {got!r}, versions.env {want!r}")
PY
)"
  if [ "$("$root/bin/elide-toolchain" version 2>/dev/null || true)" != "$TOOLCHAIN_VERSION" ]; then
    problems="${problems}elide-toolchain version does not report $TOOLCHAIN_VERSION"
  fi
  if ! cmp -s "$ROOT_DIR/rustversion" "$root/rustversion"; then
    problems="${problems}packaged rustversion does not match the Rust toolchain pin"
  fi
  if [ -z "$problems" ]; then pass "manifest"; else fail "manifest" "$(head -5 <<< "$problems")"; fi
}

# check_rust_toolchain ROOT — the bundled rustc is the versions.env pin, and the bundled cargo
# builds a crate with it that links through the bundle's clang and runs.
check_rust_toolchain() {
  local root="$1" vv tmp host var
  vv="$("$root/rust/bin/rustc" -vV 2>&1 || true)"
  if [ "$(sed -n 's/^release: //p' <<< "$vv")" != "$RUST_VERSION" ] \
      || [ "$(sed -n 's/^commit-hash: //p' <<< "$vv")" != "$RUST_REV" ]; then
    fail "rust toolchain" "rust/bin/rustc is not $RUST_VERSION ($RUST_REV): $(head -3 <<< "$vv" | xargs)"; return
  fi
  host="$(sed -n 's/^host: //p' <<< "$vv")"
  var="CARGO_TARGET_$(tr 'a-z-' 'A-Z_' <<< "$host")_LINKER"
  tmp="$(mktemp -d)"
  mkdir -p "$tmp/src"
  printf '[package]\nname = "probe"\nversion = "0.0.0"\nedition = "2024"\n' > "$tmp/Cargo.toml"
  cp "$ROOT_DIR/tests/fixtures/hello.rs" "$tmp/src/main.rs"
  if ! env RUSTC="$root/rust/bin/rustc" CARGO_HOME="$tmp/home" \
      "$var=$root/bin/$(bundle_triple_for_rust "$host")-clang" \
      "$root/rust/bin/cargo" build --offline --quiet --manifest-path "$tmp/Cargo.toml" 2>"$tmp/err"; then
    fail "rust toolchain" "cargo build: $(grep -m3 -E 'error|undefined|unable' "$tmp/err" | xargs)"; rm -rf "$tmp"; return
  fi
  if [ "$("$tmp/target/debug/probe" 2>/dev/null)" != "hello from elide-toolchain" ]; then
    fail "rust toolchain" "cargo-built program did not print the expected output"; rm -rf "$tmp"; return
  fi
  rm -rf "$tmp"
  pass "rust toolchain"
}

# check_rust ROOT TRIPLE — the bundled rustc links through <triple>-clang and a caught panic
# unwinds. gnu: the output stays within the glibc floor and needs no libgcc_s (std's -lgcc_s
# resolves to the sysroot's libgcc_s.so linker script → libunwind).
check_rust() {
  local root="$1" t="$2" rt tmp extra=() v rust_bin="$1/rust/bin"
  rt="$(rust_triple "$t")"
  if [ ! -d "$root/rust/lib/rustlib/$rt/lib" ]; then fail "rust $t" "no bundled std for $rt"; return; fi
  if [ "$(triple_libc "$t")" = musl ]; then extra=(-C target-feature=+crt-static); fi
  tmp="$(mktemp -d)"
  if ! "$rust_bin/rustc" --target "$rt" "${extra[@]}" -C "linker=$root/bin/$t-clang" \
      "$ROOT_DIR/tests/fixtures/hello.rs" -o "$tmp/hello-rs" 2>"$tmp/err"; then
    fail "rust $t" "$(grep -E 'error|undefined|unable' "$tmp/err" | head -5)"; rm -rf "$tmp"; return
  fi
  if [ "$("$tmp/hello-rs" 2>/dev/null)" != "hello from elide-toolchain" ]; then
    fail "rust $t" "program did not print the expected output (panic not caught?)"; rm -rf "$tmp"; return
  fi
  if [ "$(triple_libc "$t")" = gnu ]; then
    v="$(glibc_floor_violations "$tmp/hello-rs")"
    case " $(needed_libs "$tmp/hello-rs" | xargs) " in *" libgcc_s"*) v="${v}needs libgcc_s"$'\n' ;; esac
    if [ -n "$v" ]; then fail "rust $t" "$(head -5 <<< "$v")"; rm -rf "$tmp"; return; fi
  fi
  rm -rf "$tmp"
  pass "rust $t"
}

# check_relocatable ROOT — copy the bundle under a path containing a space and rerun the smoke tests.
check_relocatable() {
  local root="$1" moved t
  moved="$VERIFY_DIR/reloc test/renamed-toolchain"
  rm -rf "$VERIFY_DIR/reloc test"; mkdir -p "$VERIFY_DIR/reloc test"
  cp -a "$root" "$moved"
  for t in $ALL_TARGETS; do check_smoke "$moved" "$t" relocated; done
  # The marker-report gate through the moved sysroot, for the first gnu triple.
  for t in $ALL_TARGETS; do
    if [ "$(triple_libc "$t")" = gnu ]; then check_cet_report_link "$moved" "$t" relocated; break; fi
  done
  if "$moved/bin/elide-toolchain" doctor >/dev/null; then pass "doctor (relocated)"; else fail "doctor (relocated)" "see elide-toolchain doctor"; fi
  for t in $ALL_TARGETS; do
    if python3 "$ROOT_DIR/scripts/verify/clangd.py" "$moved" "$t"; then
      pass "clangd LSP (relocated) $t"
    else
      fail "clangd LSP (relocated) $t" "diagnostics, definition or rename failed"
    fi
  done
  run_sanitizer_relocated_checks "$moved"
  rm -rf "$VERIFY_DIR/reloc test"
}

# Check the extracted host library and exercise a bitcode round trip and native object emission.
check_llvm_c() {
  local root="$1" so lib t tmp out bad="" link minos
  local loader=()
  if [ "$HOST_OS" = darwin ]; then
    so="libLLVM-C.${LLVM_VERSION%.*}.dylib"
    link=libLLVM-C.dylib
    t="$ALL_TARGETS"
    loader=("-Wl,-rpath,@loader_path/../lib")
  else
    so="libLLVM-C.so.${LLVM_VERSION%.*}"
    link=libLLVM-C.so
    t="$(bundle_triple_for_libc gnu)"
  fi
  lib="$root/lib/$so"
  if [ ! -f "$lib" ] || [ "$(readlink "$root/lib/$link")" != "$so" ]; then
    fail "libLLVM-C" "missing lib/$so or its lib/$link symlink"; return
  fi
  tmp="$(mktemp -d)"
  if [ "$HOST_OS" = darwin ]; then
    [ "$(otool -D "$lib" | tail -1)" = "@rpath/$so" ] || bad="${bad}wrong install name; "
    minos="$(vtool -show-build "$lib" | awk '/minos/ && !m {m = $2} END {print m}')"
    if [ -z "$minos" ] || version_lt "$MACOS_MIN" "$minos"; then bad="${bad}unexpected minos $minos; "; fi
    if otool -L "$lib" | tail -n +3 | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/)' > "$tmp/deps"; then
      bad="${bad}non-system dependency: $(head -3 "$tmp/deps" | xargs); "
    fi
    "$root/bin/llvm-nm" -g --defined-only -j "$lib" | sed 's/^_//' | LC_ALL=C sort -u > "$tmp/have"
  else
    "$root/bin/llvm-readelf" -d "$lib" > "$tmp/dyn"
    grep -qF "Library soname: [$so]" "$tmp/dyn" || bad="${bad}SONAME is not $so; "
    "$root/bin/llvm-nm" -D --undefined-only "$lib" > "$tmp/undef"
    # Only libc's versioned symbols and weak hooks (crt registration, ZSTD_trace_*) may stay undefined.
    if awk '$1 == "U" && $2 !~ /@/' "$tmp/undef" | grep -q .; then
      bad="${bad}unresolved: $(awk '$1 == "U" && $2 !~ /@/ { print $2 }' "$tmp/undef" | head -5 | xargs); "
    fi
    "$root/bin/llvm-nm" -D --defined-only "$lib" | awk '{ print $3 }' | LC_ALL=C sort -u > "$tmp/have"
  fi
  sed -n 's/^import [^ ]* symbol=\([^ ]*\).*/\1/p' "$ROOT_DIR/seam/llvm-c/llvm_c.seam" | LC_ALL=C sort -u > "$tmp/want"
  if [ -n "$(LC_ALL=C comm -23 "$tmp/want" "$tmp/have")" ]; then
    bad="${bad}not exported: $(LC_ALL=C comm -23 "$tmp/want" "$tmp/have" | head -5 | xargs); "
  fi
  # Move the probe and its dependency away from the installation path.
  mkdir -p "$tmp/bin" "$tmp/lib"
  cp "$lib" "$tmp/lib/"
  if ! "$root/bin/$t-clang" -Werror -I"$root/include" "$ROOT_DIR/tests/fixtures/llvm-c.c" -o "$tmp/bin/probe" \
      "${loader[@]}" -L"$root/lib" -lLLVM-C 2>"$tmp/err"; then
    bad="${bad}fixture: $(head -3 "$tmp/err" | xargs); "
  elif ! out="$(LD_BIND_NOW=1 LD_LIBRARY_PATH="$tmp/lib" "$tmp/bin/probe" 2>&1)" || [ "$out" != "libLLVM-C ok" ]; then
    bad="${bad}fixture: $(head -3 <<< "$out" | xargs); "
  fi
  rm -rf "$tmp"
  if [ -z "$bad" ]; then pass "libLLVM-C"; else fail "libLLVM-C" "$bad"; fi
}

# check_wasm ROOT — per WASM_TARGETS triple: clang has the WebAssembly backend and resolves the
# shipped builtins for the short spelling (wasm32-wasip1), and a freestanding probe that calls
# __udivti3 compiles and links through bin/wasm-ld against an empty stand-in for the WASI sysroot
# consumers supply. The link is not optimized: clang would run a wasm-opt found on PATH.
check_wasm() {
  local root="$1" t short name rt tmp got
  for t in $WASM_TARGETS; do
    short="${t/-unknown-/-}" name="wasm $t"
    rt="$root/lib/clang/$LLVM_MAJOR/lib/$t/libclang_rt.builtins.a"
    if [ ! -f "$rt" ]; then fail "$name" "missing lib/clang/$LLVM_MAJOR/lib/$t/libclang_rt.builtins.a"; continue; fi
    if [ ! -e "$root/bin/wasm-ld" ]; then fail "$name" "missing bin/wasm-ld"; continue; fi
    case "$("$root/bin/clang" -print-targets 2>&1)" in
      *" ${t%%-*} "*) ;;
      *) fail "$name" "clang lacks the WebAssembly backend"; continue ;;
    esac
    got="$("$root/bin/clang" --target="$short" -print-libgcc-file-name 2>&1)"
    if [ ! "$got" -ef "$rt" ]; then fail "$name" "clang resolves the builtins to $got"; continue; fi
    tmp="$(mktemp -d)"
    mkdir -p "$tmp/sysroot/lib/$short"
    printf '!<arch>\n' > "$tmp/sysroot/lib/$short/libc.a"
    if ! "$root/bin/clang" --target="$short" -O2 -c "$ROOT_DIR/tests/fixtures/wasm-builtins.c" \
        -o "$tmp/probe.o" 2>"$tmp/err"; then
      fail "$name" "compile: $(head -3 "$tmp/err" | tr '\n' ' ')"
    elif ! "$root/bin/llvm-nm" -u "$tmp/probe.o" 2>/dev/null | grep -q '__udivti3'; then
      fail "$name" "probe does not call __udivti3"
    elif ! "$root/bin/clang" --target="$short" --sysroot="$tmp/sysroot" -nostartfiles -Wl,--no-entry \
        "$tmp/probe.o" -o "$tmp/probe.wasm" 2>"$tmp/err"; then
      fail "$name" "link: $(head -3 "$tmp/err" | tr '\n' ' ')"
    else
      pass "$name"
    fi
    rm -rf "$tmp"
  done
}

# The Xcode 27 TAPI parser regression can be checked on either host OS without an SDK.
check_xcode27_tapi() {
  local root="$1" tmp
  tmp="$(mktemp -d)"
  if "$root/bin/clang" --no-default-config --target=arm64-apple-macos12 \
      -x c -c /dev/null -o "$tmp/empty.o" \
      && "$root/bin/ld64.lld" -dylib -arch arm64 -platform_version macos 12 27 \
        -syslibroot "$ROOT_DIR/tests/fixtures/xcode27-sdk" -lSystem "$tmp/empty.o" -o "$tmp/probe.dylib"; then
    pass "Xcode 27 arm64e.x1 TAPI"
  else
    fail "Xcode 27 arm64e.x1 TAPI" "Mach-O linker rejected SDK architecture variants"
  fi
  rm -rf "$tmp"
}

check_build_tools() {
  local root="$1" v work out re
  work="$(mktemp -d)"

  v="$("$root/bin/bmake" -V MAKE_VERSION 2>&1)" || true
  if [ "$v" = "$BMAKE_VERSION" ] && [ -f "$root/share/mk/sys.mk" ]; then
    printf 'all:\n\t@echo bmake-ok\n' > "$work/Makefile"
    out="$(env -u MAKESYSPATH "$root/bin/bmake" -C "$work" all 2>&1)" || true
    if [ "$out" = "bmake-ok" ]; then
      pass "bmake $BMAKE_VERSION"
    else
      fail "bmake" "relocatable Makefile execution failed: $out"
    fi
  else
    fail "bmake" "expected $BMAKE_VERSION with share/mk/sys.mk, got: $v"
  fi

  v="$("$root/bin/ninja" --version 2>&1)" || true
  if [ "$v" = "$NINJA_VERSION" ]; then
    # shellcheck disable=SC2016 # $out is a ninja variable, not a shell variable
    printf 'rule touch\n  command = touch $out\nbuild %s/ninja.ok: touch\n' "$work" > "$work/build.ninja"
    if "$root/bin/ninja" -C "$work" >/dev/null 2>&1 && [ -f "$work/ninja.ok" ]; then
      if [ "$HOST_OS" = linux ]; then
        re="$(readelf_bin 2>/dev/null || true)"
        if [ -n "$re" ] && "$re" -d "$root/bin/ninja" 2>/dev/null | grep -q 'NEEDED.*libc++\.so'; then
          fail "ninja" "dynamically linked against libc++.so"
        else
          pass "ninja $NINJA_VERSION"
        fi
      else
        pass "ninja $NINJA_VERSION"
      fi
    else
      fail "ninja" "one-rule build.ninja execution failed"
    fi
  else
    fail "ninja" "expected $NINJA_VERSION, got: $v"
  fi

  v="$("$root/bin/pkgconf" --version 2>&1)" || true
  if [ "$v" = "$PKGCONF_VERSION" ]; then
    cat > "$work/probe.pc" <<'EOF'
prefix=/opt/probe
libdir=${prefix}/lib
includedir=${prefix}/include
Name: probe
Description: pkgconf verification probe
Version: 1.0.0
Libs: -L${libdir} -lprobe
Cflags: -I${includedir}
EOF
    out="$(PKG_CONFIG_LIBDIR="$work" PKG_CONFIG_PATH='' "$root/bin/pkgconf" --cflags --libs probe 2>&1)" || true
    if [[ "$out" == *"-I/opt/probe/include"* && "$out" == *"-lprobe"* ]]; then
      pass "pkgconf $PKGCONF_VERSION"
    else
      fail "pkgconf" "failed to resolve probe.pc: $out"
    fi
  else
    fail "pkgconf" "expected $PKGCONF_VERSION, got: $v"
  fi

  rm -rf "$work"
}

check_flang() {
  local root="$1" t rt_subdir rt_lib d out_bin v out rc env_args=()
  if [ ! -x "$root/bin/flang" ] && ! is_yes "${BUILD_FLANG:-no}"; then
    return 0
  fi
  if [ ! -x "$root/bin/flang" ]; then
    fail "flang" "BUILD_FLANG=yes but bin/flang is missing"
    return 0
  fi
  if [ "$HOST_OS" = linux ]; then
    t="$(bundle_triple_for_libc gnu)"
    rt_subdir="$t"
  else
    t="$ALL_TARGETS"
    rt_subdir="darwin"
  fi
  rt_lib="$root/lib/clang/$LLVM_MAJOR/lib/$rt_subdir/libflang_rt.runtime.a"
  if [ ! -f "$root/bin/$t-flang.cfg" ]; then
    fail "flang" "missing bin/$t-flang.cfg"
    return 0
  fi
  v="$("$root/bin/flang" --version 2>&1)" && rc=0 || rc=$?
  if [ "$rc" -ne 0 ] || [[ "$v" != *"flang version $LLVM_VERSION"* ]]; then
    fail "flang" "expected flang version $LLVM_VERSION (exit 0), got exit $rc: ${v%%$'\n'*}"
    return 0
  fi
  if [ ! -f "$root/include/flang/iso_c_binding.mod" ]; then
    fail "flang" "missing include/flang/iso_c_binding.mod"
    return 0
  fi
  if [ ! -f "$rt_lib" ]; then
    fail "flang" "missing $rt_lib"
    return 0
  fi
  # Emit into smoke_dir so glibc_floor, macos_minos, and check_containers also verify Fortran output.
  d="$(smoke_dir "$t")"
  mkdir -p "$d"
  out_bin="$d/hello-fortran"
  if [ -n "${SDKROOT:-}" ]; then env_args=("SDKROOT=$SDKROOT"); fi
  if env "${env_args[@]}" "$root/bin/flang" "$ROOT_DIR/tests/fixtures/hello.f90" -o "$out_bin" 2>"$d/flang.err"; then
    out="$("$out_bin" 2>&1)" || true
    if [ "$out" = "flang-ok" ]; then
      pass "flang $LLVM_VERSION ($t)"
    else
      fail "flang" "compiled Fortran binary printed unexpected output: $out"
    fi
  else
    fail "flang" "failed to compile and link hello.f90: $(head -3 "$d/flang.err")"
  fi
}

run_all_checks() {
  local root="$1" t re
  if [ "$HOST_OS" = linux ]; then
    re="$(readelf_bin 2>/dev/null || true)"
    if [ -z "$re" ] || [ ! -x "$re" ]; then fail "readelf" "no usable readelf/llvm-readelf found"; fi
  fi
  check_manifest "$root"
  check_rust_toolchain "$root"
  check_build_tools "$root"
  check_flang "$root"
  check_xcode27_tapi "$root"
  if "$root/bin/clangd" --version >/dev/null; then pass "clangd"; else fail "clangd" "bundled language server does not run"; fi
  check_no_build_paths "$root"
  for t in $ALL_TARGETS; do
    check_smoke "$root" "$t"
    check_werror "$root" "$t"
    check_components "$root" "$t"
    check_bitcode "$root" "$t"
    if [ "$(triple_os "$t")" = linux ]; then check_cf_markers "$root" "$t"; check_cfi_frontend "$root" "$t"; fi
    # gnu: rebuilt glibc startup objects keep the RPM symbol tables and pass the lld marker report.
    check_glibc_crt_symbols "$root" "$t"
    check_cet_report_link "$root" "$t"
    check_rust "$root" "$t"
    if [ "$(triple_os "$t")" = linux ]; then check_fat_lto "$root" "$t"; fi
    if [ "$(triple_libc "$t")" = gnu ]; then
      local personality_dir
      personality_dir="$(mktemp -d)"
      if "$root/bin/$t-clang" -nodefaultlibs "$ROOT_DIR/tests/fixtures/gcc-personality.c" \
          -lgcc_s -lc -o "$personality_dir/probe" && "$personality_dir/probe"; then
        pass "Rust C personality (-nodefaultlibs) $t"
      else
        fail "Rust C personality (-nodefaultlibs) $t" "libgcc_s shim lacks compiler-rt builtins"
      fi
      rm -rf "$personality_dir"
    fi
    run_sanitizer_checks "$root" "$t"
    case "$(triple_libc "$t")" in
      gnu) check_glibc_floor "$root" "$t"; check_interp "$root" "$t" ;;
      musl) check_musl_libc "$root" "$t"; check_shims "$root" "$t" ;;
      darwin) check_macos_minos "$root" "$t" ;;
    esac
  done
  check_wasm "$root"
  check_llvm_c "$root"
  if [ "$HOST_OS" = linux ]; then check_containers "$root"; else check_darwin_dylibs "$root"; fi
  run_feature_checks "$root"
  check_relocatable "$root"
  run_sanitizer_addon_checks "$root"
  echo "verification: $VERIFY_FAILURES failure(s)"
  [ "$VERIFY_FAILURES" -eq 0 ]
}
