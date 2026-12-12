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
VERIFY_FAILURES=0
pass() { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s: %s\n' "$1" "$2"; VERIFY_FAILURES=$((VERIFY_FAILURES + 1)); }
# shellcheck source=scripts/verify/hardening.sh
source "$ROOT_DIR/scripts/verify/hardening.sh"
G=x86_64-unknown-linux-gnu M=x86_64-unknown-linux-musl

# --- pure helpers -----------------------------------------------------------------------------
assert_eq "$(cf_marker_features x86_64)" "IBT SHSTK"
assert_eq "$(cf_marker_features aarch64)" "BTI"
assert_eq "$(cf_marker_features wasm32)" ""
assert_eq "$(cf_marker_features arm64)" ""
assert_ok    cf_note_ok x86_64 "    Properties:    x86 feature: IBT, SHSTK"
assert_ok    cf_note_ok x86_64 "  Owner Data size Description
  GNU   0x00000010 NT_GNU_PROPERTY_TYPE_0 (property note)
    Properties:    x86 ISA needed: x86-64-baseline
    Properties:    x86 feature: SHSTK, IBT"
assert_ok    cf_note_ok x86_64 "      Properties: x86 feature: IBT, SHSTK"   # GNU readelf spelling
assert_fails cf_note_ok x86_64 "    Properties:    x86 feature: SHSTK"
assert_fails cf_note_ok x86_64 "    Properties:    x86 feature: IBT"
assert_fails cf_note_ok x86_64 "    Properties:    x86 feature: IBTX, SHSTK"
assert_fails cf_note_ok x86_64 ""
assert_fails cf_note_ok x86_64 "    Properties:    aarch64 feature: BTI, PAC"
assert_ok    cf_note_ok aarch64 "    Properties:    aarch64 feature: BTI, PAC"
assert_ok    cf_note_ok aarch64 "    Properties:    aarch64 feature: BTI, PAC, GCS"
assert_ok    cf_note_ok aarch64 "      Properties: AArch64 feature: BTI, PAC"
assert_ok    cf_note_ok aarch64 "    Properties:    aarch64 feature: BTI"
assert_fails cf_note_ok aarch64 "    Properties:    aarch64 feature: PAC"
assert_fails cf_note_ok aarch64 "    Properties:    x86 feature: IBT, SHSTK"
assert_fails cf_note_ok wasm32 "    Properties:    x86 feature: IBT, SHSTK"

x86_bc='!llvm.module.flags = !{!0, !1, !2}
!0 = !{i32 8, !"cf-protection-return", i32 1}
!1 = !{i32 8, !"cf-protection-branch", i32 1}
!2 = !{i32 7, !"uwtable", i32 2}'
arm_bc='!llvm.module.flags = !{!0, !1, !2}
!0 = !{i32 8, !"branch-target-enforcement", i32 2}
!1 = !{i32 8, !"guarded-control-stack", i32 2}
!2 = !{i32 8, !"sign-return-address", i32 2}'
assert_eq "$(cf_bitcode_flags x86_64)" "cf-protection-branch cf-protection-return"
assert_eq "$(cf_bitcode_flags aarch64)" "branch-target-enforcement sign-return-address"
assert_ok    cf_bitcode_ok x86_64 "$x86_bc"
assert_fails cf_bitcode_ok x86_64 "$(grep -v return <<< "$x86_bc")"
assert_fails cf_bitcode_ok x86_64 "$(grep -v branch <<< "$x86_bc")"
assert_fails cf_bitcode_ok x86_64 "${x86_bc//i32 1\}/i32 0\}}"
assert_fails cf_bitcode_ok x86_64 "$arm_bc"
assert_fails cf_bitcode_ok x86_64 ""
assert_ok    cf_bitcode_ok aarch64 "$arm_bc"
assert_ok    cf_bitcode_ok aarch64 "${arm_bc//i32 2\}/i32 1\}}"
assert_fails cf_bitcode_ok aarch64 "$(grep -v sign-return <<< "$arm_bc")"
assert_fails cf_bitcode_ok aarch64 "$(grep -v branch-target <<< "$arm_bc")"
assert_fails cf_bitcode_ok aarch64 "$x86_bc"
assert_fails cf_bitcode_ok wasm32 "$x86_bc"

# glibc-files.txt holds sysroot-relative paths (stage 20: find . in the staging tree).
printf 'usr/lib/crt1.o\nusr/lib/crti.o\nusr/lib/libc_nonshared.a\n' > "$T/glibc.txt"
assert_ok    cf_scan_exempt $G "sysroot/$G/usr/lib/crt1.o" "$T/glibc.txt"
assert_ok    cf_scan_exempt $G "sysroot/$G/usr/lib/libc_nonshared.a" "$T/glibc.txt"
assert_fails cf_scan_exempt $G "sysroot/$G/usr/lib/libz.a" "$T/glibc.txt"
assert_fails cf_scan_exempt $G "lib/clang/$LLVM_MAJOR/lib/$G/libclang_rt.builtins.a" "$T/glibc.txt"
assert_fails cf_scan_exempt $G "lib/$G/libc++.a" "$T/glibc.txt"
assert_fails cf_scan_exempt $G "sysroot/$G+cfi/usr/lib/crt1.o" "$T/glibc.txt"
assert_fails cf_scan_exempt $G "sysroot/$G/usr/lib/crt1.o" /dev/null
for f in libc.a crt1.o Scrt1.o rcrt1.o crti.o crtn.o; do
  assert_ok cf_scan_exempt $M "sysroot/$M/usr/lib/$f" /dev/null
done
assert_fails cf_scan_exempt $M "sysroot/$M/usr/lib/libz.a" /dev/null
assert_fails cf_scan_exempt $M "sysroot/$M/usr/lib/libelidealloc-shim.a" /dev/null
assert_fails cf_scan_exempt $M "lib/clang/$LLVM_MAJOR/lib/$M/clang_rt.crtbegin.o" /dev/null
assert_fails cf_scan_exempt $M "sysroot/$G/usr/lib/crt1.o" "$T/glibc.txt"

# --- check_cf_markers over a fake bundle --------------------------------------------------------
# Members are tiny files with real magic bytes; fake readelf/objcopy/llvm-dis read NOTE=, LTO= and
# FLAGS= lines from them. GNU ar stands in for llvm-ar (same t / xN syntax).
if command -v ar >/dev/null 2>&1; then
  R="$T/root"; mkdir -p "$R/bin" "$T/m"
  printf '#!/bin/sh\nexec %s "$@" 2>/dev/null\n' "$(command -v ar)" > "$R/bin/llvm-ar"   # quiet bfd plugin
  chmod +x "$R/bin/llvm-ar"
  cat > "$T/readelf" <<'EOF'
#!/bin/sh
case "$1" in
  -n) sed -n 's/^NOTE=\(.*\)/    Properties:    x86 feature: \1/p' "$2" ;;
  -S) if grep -q '^LTO=' "$2"; then echo '  [ 5] .llvm.lto   LLVM_LTO'; fi ;;
esac
EOF
  cat > "$R/bin/llvm-objcopy" <<'EOF'
#!/bin/sh
# llvm-objcopy --dump-section .llvm.lto=OUT IN DISCARD
out="${2#*=}"
{ printf 'BC\300\336\n'; sed -n 's/^LTO=/FLAGS=/p' "$3"; } > "$out"
EOF
  # llvm-dis FILE -o OUT: one module per FLAGS= line; a second module goes to OUT.1, like a split
  # LTO unit (llvm-dis then writes OUT.0 and OUT.1).
  cat > "$R/bin/llvm-dis" <<'EOF'
#!/bin/sh
n="$(grep -c '^FLAGS=' "$1")"; k=0
grep '^FLAGS=' "$1" | while IFS= read -r line; do
  if [ "$n" -gt 1 ]; then out="$3.$k"; else out="$3"; fi
  i=0
  for f in $(printf '%s\n' "${line#FLAGS=}" | tr ',' ' '); do
    printf '!%s = !{i32 8, !"%s", i32 1}\n' "$i" "$f"; i=$((i + 1))
  done > "$out"
  k=$((k + 1))
done
EOF
  chmod +x "$T/readelf" "$R/bin/llvm-objcopy" "$R/bin/llvm-dis"
  READELF="$T/readelf"
  elf() { printf '\177ELF\n%s\n' "$@"; }   # elf LINE... > FILE
  bc() { printf 'BC\300\336\n%s\n' "$@"; }
  ok_flags="FLAGS=cf-protection-branch,cf-protection-return"
  mk() { # ARCHIVE MEMBER-FILE... (members named by basename; duplicates kept with ar q)
    local a="$1"; shift; mkdir -p "${a%/*}"; rm -f "$a"; ar qcS "$a" "$@" >/dev/null 2>&1
  }
  mkdir -p "$T/m/1" "$T/m/2"
  elf "NOTE=IBT, SHSTK" "LTO=cf-protection-branch,cf-protection-return" > "$T/m/1/a.o"
  elf "NOTE=IBT, SHSTK" "LTO=cf-protection-branch,cf-protection-return" > "$T/m/1/b.o"
  elf "NOTE=IBT, SHSTK" > "$T/m/1/asm.S.o"
  # gnu: a marked component, marked runtimes, an exempt unmarked glibc crt1.o.
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/1/a.o" "$T/m/1/b.o"
  mk "$R/lib/$G/libc++.a" "$T/m/1/a.o"
  mk "$R/lib/clang/$LLVM_MAJOR/lib/$G/libclang_rt.builtins.a" "$T/m/1/asm.S.o"
  elf "NOTE=IBT, SHSTK" > "$R/lib/clang/$LLVM_MAJOR/lib/$G/clang_rt.crtbegin.o"
  elf > "$R/sysroot/$G/usr/lib/crt1.o"
  mkdir -p "$OUT_DIR"; printf 'usr/lib/crt1.o\n' > "$OUT_DIR/glibc-files.txt"
  out="$(check_cf_markers "$R" $G)"
  assert_eq "$out" "ok    cf markers $G"

  # Review focus 1: one hand-written assembly member without the note fails the whole archive.
  elf > "$T/m/2/memcpy.S.o"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/1/a.o" "$T/m/2/memcpy.S.o" "$T/m/1/b.o"
  out="$(check_cf_markers "$R" $G)"
  assert_contains "$out" "FAIL  cf markers $G: 1 object(s) without the IBT, SHSTK marker"
  assert_contains "$out" "sysroot/$G/usr/lib/libz.a(memcpy.S.o): note"

  # Review focus 2: duplicate member names are each scanned (the second clone.lo is unmarked).
  elf "NOTE=IBT, SHSTK" > "$T/m/1/clone.lo"
  elf "NOTE=SHSTK" > "$T/m/2/clone.lo"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/1/clone.lo" "$T/m/2/clone.lo"
  out="$(check_cf_markers "$R" $G)"
  assert_contains "$out" "libz.a(clone.lo#2): note"
  assert_not_contains "$out" "clone.lo#1"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/2/clone.lo" "$T/m/1/clone.lo"
  assert_contains "$(check_cf_markers "$R" $G)" "libz.a(clone.lo#1): note"

  # Amendment 2: a fat object whose bitcode lacks the module flags fails although its note is right.
  elf "NOTE=IBT, SHSTK" "LTO=cf-protection-return" > "$T/m/2/fat.o"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/1/a.o" "$T/m/2/fat.o"
  assert_contains "$(check_cf_markers "$R" $G)" "libz.a(fat.o): bitcode"
  elf "LTO=cf-protection-branch,cf-protection-return" > "$T/m/2/fat.o"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/2/fat.o"
  assert_contains "$(check_cf_markers "$R" $G)" "libz.a(fat.o): note"
  elf "LTO=cf-protection-branch" > "$T/m/2/fat.o"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/2/fat.o"
  assert_contains "$(check_cf_markers "$R" $G)" "libz.a(fat.o): note,bitcode"
  # Pure bitcode: only the module flags count.
  bc "$ok_flags" > "$T/m/1/pure.o"; bc "FLAGS=cf-protection-branch" > "$T/m/2/pure.o"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/1/pure.o"
  assert_eq "$(check_cf_markers "$R" $G)" "ok    cf markers $G"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/2/pure.o"
  assert_contains "$(check_cf_markers "$R" $G)" "libz.a(pure.o): bitcode"
  # Split LTO units (CFI): every module needs the flags.
  bc "$ok_flags" "$ok_flags" > "$T/m/1/split.o"; bc "$ok_flags" "FLAGS=cf-protection-branch" > "$T/m/2/split.o"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/1/split.o"
  assert_eq "$(check_cf_markers "$R" $G)" "ok    cf markers $G"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/2/split.o"
  assert_contains "$(check_cf_markers "$R" $G)" "libz.a(split.o): bitcode"
  printf 'not an object\n' > "$T/m/2/junk.txt"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/2/junk.txt"
  assert_contains "$(check_cf_markers "$R" $G)" "libz.a(junk.txt): not an ELF object or bitcode"
  mk "$R/sysroot/$G/usr/lib/libz.a" "$T/m/1/a.o"

  # The unmarked glibc crt1.o is exempt only through glibc-files.txt.
  : > "$OUT_DIR/glibc-files.txt"
  assert_contains "$(check_cf_markers "$R" $G)" "sysroot/$G/usr/lib/crt1.o: note"
  printf 'usr/lib/crt1.o\n' > "$OUT_DIR/glibc-files.txt"

  # At most five offenders are named, with the total.
  for i in 1 2 3 4 5 6 7; do elf > "$R/lib/$G/bad$i.o"; done
  out="$(check_cf_markers "$R" $G)"
  assert_contains "$out" "7 object(s) without the IBT, SHSTK marker, first 5:"
  assert_contains "$out" "lib/$G/bad5.o: note"
  assert_not_contains "$out" "bad6.o"
  rm -f "$R"/lib/$G/bad*.o

  # musl: libc's own files and member-less stub archives are exempt; components are not.
  elf > "$T/m/2/memset.lo"
  mk "$R/sysroot/$M/usr/lib/libc.a" "$T/m/2/memset.lo"
  elf > "$R/sysroot/$M/usr/lib/crt1.o"
  printf '!<arch>\n' > "$R/sysroot/$M/usr/lib/libpthread.a"
  mk "$R/sysroot/$M/usr/lib/libzstd.a" "$T/m/1/a.o"
  assert_eq "$(check_cf_markers "$R" $M)" "ok    cf markers $M"
  mk "$R/sysroot/$M/usr/lib/libzstd.a" "$T/m/2/memset.lo"
  assert_contains "$(check_cf_markers "$R" $M)" "sysroot/$M/usr/lib/libzstd.a(memset.lo): note"

  # A variant scans the add-on's real files only (farm symlinks point into the base sysroot).
  mkdir -p "$R/sysroot/$G+cfi/usr/lib" "$R/lib/$G/cfi"
  ln -s "../../$G/usr/lib/crt1.o" "$R/sysroot/$G+cfi/usr/lib/crt1.o"
  bc "$ok_flags" > "$T/m/1/v.o"
  mk "$R/sysroot/$G+cfi/usr/lib/libz.a" "$T/m/1/v.o"
  mk "$R/lib/$G/cfi/libc++.a" "$T/m/1/v.o"
  assert_eq "$(check_cf_markers "$R" $G cfi)" "ok    cf markers $G (cfi)"
  bc "FLAGS=cf-protection-return" > "$T/m/2/v.o"
  mk "$R/lib/$G/cfi/libc++.a" "$T/m/2/v.o"
  assert_contains "$(check_cf_markers "$R" $G cfi)" "lib/$G/cfi/libc++.a(v.o): bitcode"
  unset READELF
else
  echo "  (ar not found: skipping the check_cf_markers archive cases)"
fi

# Not Linux, or a CPU without a marker: nothing to check, no result line.
assert_eq "$(check_cf_markers "$T/none" arm64-apple-darwin)" ""

# Wired into stage 95 for Linux triples, after the bitcode check.
checks="$(cat "$ROOT_DIR/scripts/verify/checks.sh")"
# shellcheck disable=SC2016 # literal source text
assert_contains "$checks" 'source "$ROOT_DIR/scripts/verify/hardening.sh"'
# shellcheck disable=SC2016 # literal source text
assert_contains "$checks" 'check_bitcode "$root" "$t"
    if [ "$(triple_os "$t")" = linux ]; then check_cf_markers "$root" "$t"; check_cfi_frontend "$root" "$t"; fi'

# --- check_cfi_frontend: the main bundle's clang compiles -fsanitize=cfi (issue #73) -------------
F="$T/fe"; G=x86_64-unknown-linux-gnu
mkdir -p "$F/ok/bin" "$F/bad/bin"
# A clang that needs the cfi flags, an input and -o, and writes the object.
cat > "$F/ok/bin/$G-clang" <<'SH'
#!/usr/bin/env bash
case " $* " in *" -fsanitize=cfi -flto=thin -fvisibility=hidden "*) ;; *) echo "missing cfi flags: $*" >&2; exit 1 ;; esac
out=""; while [ $# -gt 0 ]; do if [ "$1" = -o ]; then out="$2"; fi; shift; done
echo bitcode > "$out"
SH
cat > "$F/bad/bin/$G-clang" <<'SH'
#!/usr/bin/env bash
echo "clang: error: missing sanitizer ignorelist: '/x/lib/clang/23/share/cfi_ignorelist.txt'" >&2; exit 1
SH
chmod +x "$F/ok/bin/$G-clang" "$F/bad/bin/$G-clang"
VERIFY_FAILURES=0
assert_eq "$(check_cfi_frontend "$F/ok" $G)" "ok    cfi front-end $G"
assert_eq "$(check_cfi_frontend "$F/bad" $G)" \
  "FAIL  cfi front-end $G: clang: error: missing sanitizer ignorelist: '/x/lib/clang/23/share/cfi_ignorelist.txt'"
assert_eq "$(check_cfi_frontend "$F/bad" arm64-apple-darwin)" "" "Linux only"

rm -rf "$T"
finish
