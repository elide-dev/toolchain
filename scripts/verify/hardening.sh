# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Control-flow marker scan (spec 2026-12-11 section 4.3). Every Linux object this project compiles
# carries the GNU property note for its CPU (x86_64: IBT and SHSTK; aarch64: BTI and PAC), and every
# bitcode module the module flags the LTO code generator turns into that note. The linker keeps a
# marker only if every input has it, so one unmarked member (hand-written assembly without a
# .note.gnu.property, or bitcode built without the flag) silently unmarks a consumer's output.

# cf_marker_features CPU — the property-note features required for CPU, space separated.
# aarch64 requires BTI only: it is the bit the loader enforces and one unmarked input clears.
# The PAC bit is informational, and hand-written assembly that keeps its return address
# unsigned (aws-lc's s2n-bignum, ML-KEM and ML-DSA routines) rightly leaves it out. Compiled
# code is still held to PAC through its `sign-return-address` module flag (cf_bitcode_flags).
cf_marker_features() {
  case "$1" in
    x86_64) echo "IBT SHSTK" ;;
    aarch64) echo "BTI" ;;
    *) echo "" ;;
  esac
}

# cf_bitcode_flags CPU — the LLVM module flags the code generator turns into those features
# (X86AsmPrinter emits IBT/SHSTK from cf-protection-branch/-return; AArch64 BTI/PAC from
# branch-target-enforcement/sign-return-address).
cf_bitcode_flags() {
  case "$1" in
    x86_64) echo "cf-protection-branch cf-protection-return" ;;
    aarch64) echo "branch-target-enforcement sign-return-address" ;;
    *) echo "" ;;
  esac
}

# cf_note_ok CPU NOTES_TEXT — status 0 when `readelf -n` text has a "<cpu> feature:" property line
# listing every feature cf_marker_features names for CPU.
cf_note_ok() {
  local want f line list label
  want="$(cf_marker_features "$1")"
  [ -n "$want" ] || return 1
  case "$1" in x86_64) label="x86" ;; *) label="$1" ;; esac
  while IFS= read -r line; do
    # llvm-readelf: "x86 feature: IBT, SHSTK"; GNU readelf: "x86 feature: IBT, SHSTK" / "AArch64 feature: BTI, PAC".
    shopt -s nocasematch
    case "$line" in *"$label feature:"*) ;; *) shopt -u nocasematch; continue ;; esac
    shopt -u nocasematch
    list=",${line#*eature:},"; list="${list// /}"
    for f in $want; do
      case "$list" in *",$f,"*) ;; *) continue 2 ;; esac
    done
    return 0
  done <<< "$2"
  return 1
}

# cf_bitcode_ok CPU LLVM_DIS_TEXT — status 0 when the disassembled module sets every module flag
# cf_bitcode_flags names for CPU to a non-zero value (`!{i32 8, !"cf-protection-branch", i32 1}`).
cf_bitcode_ok() {
  local want f
  want="$(cf_bitcode_flags "$1")"
  [ -n "$want" ] || return 1
  for f in $want; do
    grep -qE "^![0-9]+ = !\{i32 [0-9]+, !\"$f\", i32 [1-9][0-9]*\}" <<< "$2" || return 1
  done
}

# cf_bitcode_modules_ok LLVM_BIN CPU FILE TMP — cf_bitcode_ok for every module of bitcode FILE.
cf_bitcode_modules_ok() {
  local bin="$1" cpu="$2" f="$3" d="$4/cf-dis" out n=0
  mkdir -p "$d"; rm -f "$d"/m.ll "$d"/m.ll.*
  "$bin/llvm-dis" "$f" -o "$d/m.ll" 2>/dev/null || return 1
  for out in "$d/m.ll" "$d"/m.ll.*; do
    [ -f "$out" ] || continue
    n=$((n + 1))
    cf_bitcode_ok "$cpu" "$(cat "$out")" || return 1
  done
  [ "$n" -gt 0 ]
}

# cf_scan_exempt TRIPLE RELPATH GLIBC_LIST — status 0 when the bundle-relative RELPATH is not ours
# to mark: on gnu, glibc's prebuilt files (GLIBC_LIST holds sysroot-relative paths, as stage 20
# writes glibc-files.txt); on musl, musl libc's own files (its assembly has no landing pads and its
# loader never enables the features, spec section 4.1). musl's member-less stub archives need no
# entry: they hold nothing to scan. Nothing else is exempt.
cf_scan_exempt() {
  local t="$1" rel="$2" list="$3" srel
  srel="${rel#"sysroot/$t/"}"
  [ "$srel" != "$rel" ] || return 1   # only the libc sysroot holds third-party prebuilt files
  case "$(triple_libc "$t")" in
    gnu) [ -f "$list" ] && grep -qxF "$srel" "$list" ;;
    musl)
      case "$srel" in
        usr/lib/libc.a|usr/lib/crt1.o|usr/lib/Scrt1.o|usr/lib/rcrt1.o|usr/lib/crti.o|usr/lib/crtn.o) return 0 ;;
        *) return 1 ;;
      esac ;;
    *) return 1 ;;
  esac
}

# cf_member_problem ROOT CPU FILE TMP — prints why FILE (an object or extracted archive member)
# lacks the marker, or nothing when it has it. A fat object must pass both the note and the
# bitcode check; pure bitcode only the bitcode check.
cf_member_problem() {
  local root="$1" cpu="$2" m="$3" tmp="$4" kind bc="" problems=""
  kind="$(head -c 4 "$m" | od -An -tx1 | tr -d ' \n')"
  case "$kind" in
    4243c0de) bc="$m" ;;
    7f454c46)
      cf_note_ok "$cpu" "$("$(readelf_bin)" -n "$m" 2>/dev/null)" || problems="note"
      if "$(readelf_bin)" -S "$m" 2>/dev/null | grep -qF '.llvm.lto'; then
        rm -f "$tmp/cf.bc"
        if "$root/bin/llvm-objcopy" --dump-section ".llvm.lto=$tmp/cf.bc" "$m" "$tmp/cf-discard.o" 2>/dev/null \
            && [ -s "$tmp/cf.bc" ]; then
          bc="$tmp/cf.bc"
        else
          problems="${problems:+$problems,}unreadable .llvm.lto"
        fi
      fi ;;
    *) printf 'not an ELF object or bitcode (magic %s)\n' "$kind"; return ;;
  esac
  # Every module counts: CFI's split LTO units hold two per object (bitcode_modules_text).
  if [ -n "$bc" ] && ! cf_bitcode_modules_ok "$root/bin" "$cpu" "$bc" "$tmp"; then
    problems="${problems:+$problems,}bitcode"
  fi
  if [ -n "$problems" ]; then printf '%s\n' "$problems"; fi
}

# cf_scan_files ROOT TRIPLE GLIBC_LIST — one "PATH(MEMBER#K): PROBLEM" line per unmarked object
# under the files given on stdin (bundle-absolute .o and .a paths). Archive members are checked
# per occurrence: duplicates (musl-style clone.lo twice) are extracted one at a time with `llvm-ar xN`.
cf_scan_files() {
  local root="$1" t="$2" list="$3" cpu f rel tmp names name n k p m
  local -A total seen
  cpu="$(triple_cpu "$t")"
  tmp="$(mktemp -d)"
  while IFS= read -r f; do
    rel="${f#"$root"/}"
    if cf_scan_exempt "$t" "$rel" "$list"; then continue; fi
    case "$f" in
      *.o)
        p="$(cf_member_problem "$root" "$cpu" "$f" "$tmp")"
        if [ -n "$p" ]; then printf '%s: %s\n' "$rel" "$p"; fi ;;
      *.a)
        if ! names="$("$root/bin/llvm-ar" t "$f" 2>/dev/null)"; then printf '%s: cannot list members\n' "$rel"; continue; fi
        total=(); seen=(); n=0
        while IFS= read -r name; do
          [ -n "$name" ] || continue
          total[$name]=$(( ${total[$name]:-0} + 1 ))
        done <<< "$names"
        while IFS= read -r name; do
          [ -n "$name" ] || continue
          n=$((n + 1))
          seen[$name]=$(( ${seen[$name]:-0} + 1 ))
          k="${seen[$name]}"
          rm -rf "$tmp/m"; mkdir -p "$tmp/m"
          if ! (cd "$tmp/m" || exit 1; "$root/bin/llvm-ar" xN "$k" "$f" "$name") || [ ! -f "$tmp/m/$name" ]; then
            printf '%s(%s#%s): cannot extract\n' "$rel" "$name" "$k"; continue
          fi
          m="$tmp/m/$name"
          p="$(cf_member_problem "$root" "$cpu" "$m" "$tmp")"
          if [ -n "$p" ]; then
            if [ "${total[$name]}" -gt 1 ]; then printf '%s(%s#%s): %s\n' "$rel" "$name" "$k" "$p"
            else printf '%s(%s): %s\n' "$rel" "$name" "$p"; fi
          fi
        done <<< "$names" ;;
    esac
  done
  rm -rf "$tmp"
}

# check_cf_markers ROOT TRIPLE [VARIANT] — every .o and every archive member we built for a Linux
# TRIPLE carries the control-flow marker (spec section 4.3). Without VARIANT: sysroot/<T>/usr/lib,
# lib/<T> and lib/clang/<major>/lib/<T> of the main bundle. With VARIANT (a sanitizer add-on
# extracted over ROOT): the add-on's real files in sysroot/<T>+<V>/usr/lib and lib/<T>/<V>; the
# farm's symlinks point into the base sysroot, which the main check covers.
check_cf_markers() {
  local root="$1" t="$2" v="${3:-}" name="cf markers $2${3:+ ($3)}" list="$OUT_DIR/glibc-files.txt" want bad count
  want="$(cf_marker_features "$(triple_cpu "$t")")"
  if [ "$(triple_os "$t")" != linux ] || [ -z "$want" ]; then return 0; fi
  if [ -n "$v" ]; then
    bad="$(find "$root/sysroot/$t+$v/usr/lib" "$root/lib/$t/$v" -type f \( -name '*.o' -o -name '*.a' \) 2>/dev/null \
      | sort | cf_scan_files "$root" "$t" /dev/null)"
  else
    bad="$(find "$root/sysroot/$t/usr/lib" "$root/lib/$t" "$root/lib/clang/$LLVM_MAJOR/lib/$t" \
      -type f \( -name '*.o' -o -name '*.a' \) 2>/dev/null | sort | cf_scan_files "$root" "$t" "$list")"
  fi
  if [ -z "$bad" ]; then pass "$name"; return; fi
  count="$(printf '%s\n' "$bad" | wc -l | tr -d ' ')"
  # The summary names five; the full list goes to the stage log (and the build-logs artifact).
  printf '%s\n' "$bad" | sed "s/^/      unmarked ($name): /" >&2
  fail "$name" "$count object(s) without the ${want// /, } marker, first $(( count < 5 ? count : 5 )): $(printf '%s\n' "$bad" | head -5 | paste -sd ';' - | sed 's/;/; /g')"
}

# check_cfi_frontend ROOT TRIPLE — the main bundle's clang compiles with -fsanitize=cfi for a Linux
# TRIPLE (issue #73: without lib/clang/<major>/share/cfi_ignorelist.txt the driver refuses every
# cfi scheme). Compile only: a checked link and run need the cfi add-on (check_cfi_canaries).
check_cfi_frontend() {
  local root="$1" t="$2" name="cfi front-end $2" tmp err
  [ "$(triple_os "$t")" = linux ] || return 0
  tmp="$(mktemp -d)"
  printf 'int f(int x){return x;} int (*p)(int)=f; int g(void){return p(1);}\n' > "$tmp/icall.c"
  if err="$("$root/bin/$t-clang" -fsanitize=cfi -flto=thin -fvisibility=hidden -O2 -c "$tmp/icall.c" -o "$tmp/icall.o" 2>&1)" \
      && [ -s "$tmp/icall.o" ]; then
    pass "$name"
  else
    fail "$name" "$(printf '%s\n' "$err" | head -3 | paste -sd ' ' -)"
  fi
  rm -rf "$tmp"
}

# check_glibc_crt_symbols ROOT TRIPLE — gnu: the startup objects stage 20 rebuilt from the glibc
# 2.17 sources (crt1.o … libpthread_nonshared.a, issue #78) define and require exactly the global
# symbols of the RPM files they replace, member by member, with the same binding, visibility and
# type. Stage 20 stored the RPM's table in glibc-crt-symbols.txt and refused to install on a
# mismatch; this re-checks what was packaged.
check_glibc_crt_symbols() {
  local root="$1" t="$2" name="glibc startup symbols $2" list="$OUT_DIR/glibc-crt-symbols.txt" want got delta n
  [ "$(triple_libc "$t")" = gnu ] || return 0
  if [ ! -s "$list" ]; then fail "$name" "missing $list (stage 20 writes it)"; return; fi
  want="$(cat "$list")"
  got="$(glibc_crt_symtab_files "$root/bin/llvm-readelf" "$root/sysroot/$t/usr/lib" "$(triple_cpu "$t")")"
  delta="$(glibc_crt_symtab_diff "$want" "$got")"
  if [ -z "$delta" ]; then pass "$name"; return; fi
  n="$(printf '%s\n' "$delta" | wc -l | tr -d ' ')"
  printf '%s\n' "$delta" | sed "s/^/      ($name) /" >&2
  fail "$name" "$n difference(s) from the RPM (-RPM +bundle), first: $(printf '%s\n' "$delta" | head -3 | paste -sd ';' - | sed 's/;/; /g')"
}

# cf_report_option CPU — lld's per-input marker report for CPU (-z <option>=error|warning).
cf_report_option() {
  case "$1" in
    x86_64) echo cet-report ;;
    aarch64) echo bti-report ;;
    *) echo "" ;;
  esac
}

# cf_report_inputs — the inputs lld's -z cet-report / -z bti-report lines on stdin name, one per
# line ("ld.lld: error: /x/libc.a(printf.o): -z cet-report: file does not have …").
cf_report_inputs() {
  sed -n -E 's/^.*: (warning|error): (.*): -z (cet|bti)-report: .*$/\2/p' | LC_ALL=C sort -u
}

# cf_report_offenders ROOT TRIPLE GLIBC_LIST — the reported inputs (stdin, as cf_report_inputs
# prints them) that are not exempt glibc files of ROOT's sysroot (cf_scan_exempt).
cf_report_offenders() {
  local root="$1" t="$2" list="$3" in path abs rroot rel
  rroot="$(cd "$root" && pwd -P)"
  while IFS= read -r in; do
    [ -n "$in" ] || continue
    path="${in%%(*}"
    abs="$(realpath -m -- "$path" 2>/dev/null || printf '%s' "$path")"
    rel="${abs#"$rroot"/}"
    if [ "$rel" != "$abs" ] && cf_scan_exempt "$t" "$rel" "$list"; then continue; fi
    printf '%s\n' "$in"
  done
}

# cf_link_problem ERRFILE — why a link failed: the unmarked inputs lld reported, else its first lines.
cf_link_problem() {
  local named
  named="$(cf_report_inputs < "$1")"   # whole list first: no SIGPIPE under pipefail
  named="$(sed -n '1,3p' <<< "$named" | paste -sd ' ' -)"
  if [ -n "$named" ]; then printf 'unmarked %s\n' "$named"; else head -2 "$1" | paste -sd ' ' -; fi
}

# check_cet_report_link ROOT TRIPLE [LABEL] — gnu: the standing link gate of issue #78. hello.c and
# hello.cpp (libc++) link as dynamic PIEs and hello.c with -pg (gcrt1.o, non-PIE) under
# -z cet-report=error (x86_64) or -z bti-report=error (aarch64), and run. A -static hello.c links
# and runs under the =warning form, and every input it reports must be one of glibc's own
# prebuilt files (libc.a and its siblings, which are not rebuilt): our startup objects and
# runtimes must never be named. Canary: hello.c plus a one-function assembly object without the
# property note must fail the =error link, naming that object. Proves link-time marking only.
check_cet_report_link() {
  local root="$1" t="$2" label="${3:-}" opt tmp name cc cxx probs=() off hf=()
  local list="$OUT_DIR/glibc-files.txt" msg="hello from elide-toolchain" fx="$ROOT_DIR/tests/fixtures"
  [ "$(triple_libc "$t")" = gnu ] || return 0
  opt="$(cf_report_option "$(triple_cpu "$t")")"
  [ -n "$opt" ] || return 0
  name="$opt link $t${label:+ ($label)}"
  cc="$root/bin/$t-clang"; cxx="$root/bin/$t-clang++"
  # The cfg adds no control-flow flag for consumers' code: compile the fixtures as a consumer
  # who wants the marker would (the gate is about everything else the link pulls in).
  read -r -a hf <<< "$(hardening_flags "$t")"
  tmp="$(mktemp -d)"
  if ! "$cc" "${hf[@]}" -fPIE -pie "$fx/hello.c" -Wl,-z,"$opt"=error -o "$tmp/pie-c" 2>"$tmp/err"; then
    probs+=("C PIE: $(cf_link_problem "$tmp/err")")
  elif [ "$("$tmp/pie-c")" != "$msg" ]; then probs+=("C PIE did not run"); fi
  if ! "$cxx" "${hf[@]}" -fPIE -pie "$fx/hello.cpp" -Wl,-z,"$opt"=error -o "$tmp/pie-cxx" 2>"$tmp/err"; then
    probs+=("C++ PIE: $(cf_link_problem "$tmp/err")")
  elif [ "$("$tmp/pie-cxx")" != "$msg" ]; then probs+=("C++ PIE did not run"); fi
  if ! "$cc" "${hf[@]}" -pg -no-pie "$fx/hello.c" -Wl,-z,"$opt"=error -o "$tmp/pg-c" 2>"$tmp/err"; then
    probs+=("C -pg: $(cf_link_problem "$tmp/err")")
  elif [ "$(cd "$tmp" && ./pg-c)" != "$msg" ]; then probs+=("C -pg did not run"); fi
  # glibc 2.17's libpthread.a is one object that redefines libc.a symbols (__libc_sigaction, ...);
  # lld pulls it late (libunwind's .deplibs), so link it whole and first, as glibc advises.
  if ! "$cc" "${hf[@]}" -static "$fx/hello.c" -Wl,--whole-archive -lpthread -Wl,--no-whole-archive \
      -Wl,-z,"$opt"=warning -o "$tmp/static-c" 2>"$tmp/err"; then
    probs+=("C -static: $(head -2 "$tmp/err" | paste -sd ' ' -)")
  else
    # Collect the whole list, then trim: `| head -3` in the pipeline could SIGPIPE the producer and
    # abort stage 95 (errexit + pipefail) instead of recording the failure.
    off="$(cf_report_inputs < "$tmp/err" | cf_report_offenders "$root" "$t" "$list")"
    off="$(sed -n '1,3p' <<< "$off" | paste -sd ' ' -)"
    if [ -n "$off" ]; then probs+=("C -static: unmarked non-glibc $off"); fi
    if [ "$("$tmp/static-c")" != "$msg" ]; then probs+=("C -static did not run"); fi
  fi
  # Canary: an assembly function without .note.gnu.property must fail the same gate, by name.
  printf '\t.text\n\t.globl elide_cf_canary\n\t.type elide_cf_canary, %%function\nelide_cf_canary:\n\tret\n' > "$tmp/canary.s"
  if ! "$cc" -c "$tmp/canary.s" -o "$tmp/canary.o" 2>"$tmp/err"; then
    probs+=("canary: cannot assemble: $(head -2 "$tmp/err" | paste -sd ' ' -)")
  elif "$cc" "${hf[@]}" -fPIE -pie "$fx/hello.c" "$tmp/canary.o" -Wl,-z,"$opt"=error -o "$tmp/canary" 2>"$tmp/err"; then
    probs+=("canary: an unmarked object linked under -z $opt=error")
  elif ! cf_report_inputs < "$tmp/err" | grep -q 'canary\.o$'; then
    probs+=("canary: the link failed without naming canary.o: $(head -2 "$tmp/err" | paste -sd ' ' -)")
  fi
  rm -rf "$tmp"
  if [ "${#probs[@]}" -eq 0 ]; then pass "$name"; else fail "$name" "$(printf '%s; ' "${probs[@]}" | sed 's/; $//')"; fi
}
