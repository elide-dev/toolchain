# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# glibc 2.17's startup objects with control-flow markers (issue #78). The gnu sysroot's glibc is
# CentOS 7.9's prebuilt RPMs, whose crt1.o, Scrt1.o, gcrt1.o, Mcrt1.o, crti.o, crtn.o,
# libc_nonshared.a and libpthread_nonshared.a carry no CET or BTI property note. The linker ANDs
# that note across relocatable inputs, so they unmarked every gnu output. Stage 20 rebuilds exactly
# those files from the pinned glibc 2.17 source RPM (same release line, RHEL patches applied in
# the spec's %prep order) with the stage-1 clang and -fcf-protection=full or
# -mbranch-protection=standard, and checks that every rebuilt object defines and requires exactly
# the RPM's global symbols. src/glibc-crt holds the configure stand-ins and the object table;
# src/patches/glibc-crt adds the landing pads to the hand-written assembly.

GLIBC_CRT_DIR="$ROOT_DIR/src/glibc-crt"

# glibc_crt_table KIND CPU — the KIND lines of src/glibc-crt/objects.txt for CPU, without the kind
# and CPU columns, with @ARCH@ replaced; fails for a CPU the table does not support.
glibc_crt_table() {
  local kind="$1" cpu="$2"
  case "$cpu" in x86_64|aarch64) ;; *) return 1 ;; esac
  awk -v k="$kind" -v c="$cpu" '
    /^[[:space:]]*(#|$)/ { next }
    $1 == k && ($2 == "*" || $2 == c) {
      line = ""
      for (i = 3; i <= NF; i++) line = line (i > 3 ? " " : "") $i
      gsub(/@ARCH@/, c, line)
      print line
    }' "$GLIBC_CRT_DIR/objects.txt"
}

# glibc_crt_files CPU — the files stage 20 installs into SYSROOT/usr/lib, one per line.
glibc_crt_files() {
  local t
  t="$(glibc_crt_table inst "$1")" || return 1
  # shellcheck disable=SC2086 # one file per word
  printf '%s\n' $t
}

# glibc_crt_members CPU ARCHIVE — ARCHIVE's members in order (nothing for a non-archive).
glibc_crt_members() { glibc_crt_table ar "$1" | awk -v a="$2" '$1 == a { for (i = 2; i <= NF; i++) print $i }'; }

# glibc_crt_links CPU — "OUTPUT INPUT..." per relocatable link, in dependency order.
glibc_crt_links() { glibc_crt_table ld "$1"; }

# glibc_crt_compiles CPU — "OBJECT SUBDIR FLAVOR MODULE SOURCE" per compile.
glibc_crt_compiles() { glibc_crt_table cc "$1"; }

# glibc_crt_sysdirs CPU — the include search path between the object directory and the source root.
glibc_crt_sysdirs() { sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' "$GLIBC_CRT_DIR/sysdirs.$1"; }

# glibc_crt_flavor_flags CPU FLAVOR — compile flags, one per line, for an object flavor:
# glibc's Makeconfig CPPFLAGS/CFLAGS for .o, .os and .oS, the CentOS build's C flags (its
# warning set is gcc 4.8's; the one clang warning that changes the output, an attribute it
# ignores after a gnu_inline definition, is an error instead), no stack protector (the build
# had none), no LTO (these are native-only objects for every link), and the control-flow flags.
glibc_crt_flavor_flags() {
  local cpu="$1" flavor="$2" lang suffix
  lang="${flavor%%.*}"; suffix="${flavor#*.}"
  case "$lang.$suffix" in c.o|c.oS|S.o|S.os|S.oS) ;; *) return 1 ;; esac
  if [ "$lang" = c ]; then
    printf '%s\n' -std=gnu99 -fgnu89-inline -DNDEBUG -O3 -Wno-everything -Werror=ignored-attributes \
      -fasynchronous-unwind-tables \
      -fmerge-all-constants -frounding-math -fstack-clash-protection -g -fno-stack-protector
    [ "$cpu" != x86_64 ] || printf '%s\n' -mtune=generic
  else
    printf '%s\n' -DASSEMBLER -g -Wa,--noexecstack -include "$GLIBC_CRT_DIR/gnu-property.h"
  fi
  case "$suffix" in
    o) printf '%s\n' -fno-pic ;;
    os) printf '%s\n' -DPIC -DSHARED ;;
    oS) [ "$lang" = S ] || printf '%s\n' -fPIC; printf '%s\n' -DPIC -DLIBC_NONSHARED=1 ;;
  esac
  hardening_flags "$cpu-unknown-linux-gnu" | tr ' ' '\n' | sed '/^$/d'
}

# glibc_srpm_patches SPEC — the patch files %prep applies, in order. Only `%patchN -p1` and
# `%patch -P N -p1` are understood; patches in %ifarch %{arm} blocks (32-bit Arm only) are
# skipped. A patch under any other conditional, another strip level or an unknown patch number
# fails: the order must be exactly the spec's for x86_64 and aarch64.
glibc_srpm_patches() {
  awk '
    function fail(msg) { print "glibc_srpm_patches: " msg > "/dev/stderr"; bad = 1; exit 1 }
    /^Patch[0-9]+:/ { n = $1; sub(/^Patch/, "", n); sub(/:$/, "", n); file[n + 0] = $2; next }
    /^%prep/ { prep = 1; next }
    /^%build/ { prep = 0; next }
    !prep { next }
    /^%ifarch[[:space:]]+%\{arm\}[[:space:]]*$/ { kind[++depth] = "arm"; next }
    /^%(if|ifarch|ifnarch)([[:space:]]|$)/ { kind[++depth] = "other"; next }
    /^%(else|elif)/ { if (depth && kind[depth] == "arm") fail("%else in an %ifarch %{arm} block"); next }
    /^%endif/ { if (depth) depth--; next }
    /^%patch/ {
      skip = 0
      for (i = 1; i <= depth; i++) {
        if (kind[i] == "other") fail("%patch under an unsupported conditional: " $0)
        skip = 1
      }
      if (skip) next
      line = $0; n = ""
      if (line ~ /^%patch[0-9]+ -p1$/) { n = $1; sub(/^%patch/, "", n) }
      else if (line ~ /^%patch -P [0-9]+ -p1$/) { n = $3 }
      else fail("unsupported %patch line: " line)
      if (!((n + 0) in file)) fail("no Patch" n)
      print file[n + 0]
    }
    END { if (bad) exit 1 }' "$1"
}

# glibc_crt_unexempt CPU LIST — drop the rebuilt files from glibc-files.txt (sysroot-relative
# paths), so check_cf_markers scans them as ours. Idempotent.
glibc_crt_unexempt() {
  local cpu="$1" list="$2" f pat=()
  [ -f "$list" ] || return 1
  for f in $(glibc_crt_files "$cpu"); do pat+=(-e "usr/lib/$f"); done
  [ "${#pat[@]}" -gt 0 ] || return 1
  grep -vxF "${pat[@]}" "$list" > "$list.tmp" || true
  mv -f "$list.tmp" "$list"
}

# glibc_crt_symtab NAME — normalise `llvm-readelf --wide -s` text (stdin) of one object or
# archive called NAME to sorted "NAME[(MEMBER)] SYMBOL BIND VIS UND|DEF TYPE" lines: non-local
# symbols only, without _GLOBAL_OFFSET_TABLE_ (gcc 4.8 names it where clang uses GOTPCREL
# relocations alone; the linker defines it either way). A file or member without such symbols
# prints "NAME[(MEMBER)] -", so a missing member still shows.
glibc_crt_symtab() {
  awk -v name="$1" '
    function flush() { if (cur != "" && !seen[cur]) print cur " -" }
    /^File: / {
      flush()
      m = $0; sub(/^.*\(/, "", m); sub(/\)$/, "", m)
      cur = name "(" m ")"; next
    }
    /^Symbol table / { if (cur == "") cur = name; next }
    $1 ~ /^[0-9]+:$/ && NF >= 8 {
      if ($5 == "LOCAL" || $8 == "_GLOBAL_OFFSET_TABLE_") next
      print cur, $8, $5, $6, ($7 == "UND" ? "UND" : "DEF"), $4
      seen[cur] = 1
    }
    END { if (cur == "") cur = name; flush() }' | LC_ALL=C sort
}

# glibc_crt_symtab_files READELF DIR CPU — glibc_crt_symtab of every installed file in DIR.
glibc_crt_symtab_files() {
  local readelf="$1" dir="$2" cpu="$3" f
  for f in $(glibc_crt_files "$cpu"); do
    [ -f "$dir/$f" ] || { printf '%s missing\n' "$f"; continue; }
    "$readelf" --wide -s "$dir/$f" | glibc_crt_symtab "$f"
  done
}

# glibc_crt_symtab_sane TABLE — status 0 when the normalised TABLE (glibc_crt_symtab_files) has
# crt1.o's _start as a defined global function: the reference table was actually read.
glibc_crt_symtab_sane() {
  grep -qE '^crt1\.o _start GLOBAL [A-Z]+ DEF FUNC$' <<< "$1"
}

# glibc_crt_symtab_diff EXPECTED ACTUAL — unified-diff lines (-expected/+actual) where the two
# normalised tables differ; nothing when they match.
glibc_crt_symtab_diff() {
  diff <(printf '%s\n' "$1") <(printf '%s\n' "$2") | sed -n 's/^< /-/p; s/^> /+/p'
}

# fetch_glibc_srpm — download (cached, sha256-checked) the pinned glibc source RPM; prints its path.
fetch_glibc_srpm() {
  local name
  name="$(basename "$GLIBC_SRPM_URL")"
  fetch_pinned "$GLIBC_SRPM_URL" "$GLIBC_SRPM_SHA256" "$CACHE_DIR/glibc-rpms/$name"
  printf '%s\n' "$CACHE_DIR/glibc-rpms/$name"
}

# glibc_crt_prepare SRPM WORK — WORK/src/<tree>: the SRPM's tarballs (%setup -b1) with every
# %prep patch applied in order (no fuzz), the spec's md5 check, then src/patches/glibc-crt.
# Prints the source tree.
glibc_crt_prepare() {
  local srpm="$1" work="$2" spec tree p
  mkdir -p "$work/srpm" "$work/src"
  python3 -I "$ROOT_DIR/scripts/rpm-extract.py" "$srpm" "$work/srpm" || die "cannot extract the glibc SRPM $srpm"
  spec="$work/srpm/glibc.spec"
  [ -f "$spec" ] || die "no glibc.spec in $srpm"
  tree="$(sed -n 's/^%define glibcsrcdir //p' "$spec")"
  [ -n "$tree" ] && [ -f "$work/srpm/$tree.tar.gz" ] && [ -f "$work/srpm/$tree-releng.tar.gz" ] \
    || die "unexpected glibc SRPM layout (glibcsrcdir '$tree')"
  tar -C "$work/src" -xzf "$work/srpm/$tree.tar.gz" || die "cannot unpack $tree.tar.gz from the glibc SRPM"
  tar -C "$work/src" -xzf "$work/srpm/$tree-releng.tar.gz" || die "cannot unpack $tree-releng.tar.gz from the glibc SRPM"
  glibc_srpm_patches "$spec" > "$work/patches.txt" || die "cannot read the %prep patch order of $spec"
  while IFS= read -r p; do
    patch -d "$work/src/$tree" -p1 -s --fuzz=0 -N -i "$work/srpm/$p" >/dev/null \
      || die "glibc SRPM patch $p does not apply"
  done < "$work/patches.txt"
  (cd "$work/src/$tree" && md5sum --quiet -c "$work/srpm/verify.md5") >&2 || die "glibc verify.md5 failed after patching"
  apply_patches glibc-crt "$work/src/$tree" >&2
  printf '%s\n' "$work/src/$tree"
}

# glibc_crt_compile CC RESOURCE_DIR SYSROOT SRC OBJ CPU OBJECT SUBDIR FLAVOR MODULE SOURCE — one
# compile as glibc's Makefiles run it: from SRC/SUBDIR, with the objdir and sysdirs search path,
# libc-modules.h and libc-symbols.h forced in, the kernel headers from SYSROOT.
glibc_crt_compile() {
  local cc="$1" rd="$2" sysroot="$3" src="$4" obj="$5" cpu="$6" o="$7" subdir="$8" flavor="$9"
  local module="${10}" source="${11}" d flags=() inc=(-I../include -I"$obj") in
  mapfile -t flags < <(glibc_crt_flavor_flags "$cpu" "$flavor")
  [ "${#flags[@]}" -gt 0 ] || die "glibc-crt: unknown flavor $flavor"
  while IFS= read -r d; do inc+=(-I"../$d"); done < <(glibc_crt_sysdirs "$cpu")
  inc+=(-I.. -I../libio -I.)
  if [ "$source" = - ]; then in=(-x c /dev/null); else in=("../$source"); fi
  (cd "$src/$subdir" && "$cc" --no-default-config --target="$cpu-unknown-linux-gnu" -c "${flags[@]}" \
    -nostdinc "${inc[@]}" -isystem "$rd/include" -isystem "$sysroot/usr/include" -D_LIBC_REENTRANT \
    -include "$obj/libc-modules.h" -DMODULE_NAME="$module" -include ../include/libc-symbols.h \
    "${in[@]}" -o "$obj/$o") || die "glibc-crt: compiling $o from $source failed"
}

# build_glibc_crt SYSROOT CPU — rebuild the startup objects for CPU and install them into
# SYSROOT/usr/lib over the RPM's (stage 20, after the RPM files are in place). Fails unless every
# rebuilt file defines and requires exactly the RPM's global symbols; the RPM's table is kept in
# $OUT_DIR/glibc-crt-symbols.txt for check_glibc_crt_symbols. The files leave glibc-files.txt.
build_glibc_crt() {
  local sysroot="$1" cpu="$2" s="$STAGE1_DIR/bin" work srpm src obj rd line out ins a f want got delta
  [ -x "$s/clang" ] || die "stage-1 clang missing; run 10-llvm-stage1"
  work="$BUILD_DIR/glibc-crt"
  fresh_dir "$work"
  srpm="$(fetch_glibc_srpm)" || die "glibc-crt: cannot fetch the pinned glibc SRPM"
  src="$(glibc_crt_prepare "$srpm" "$work")" || die "glibc-crt: cannot prepare the glibc sources"
  obj="$work/obj"
  mkdir -p "$obj"
  cp "$GLIBC_CRT_DIR/config.h" "$GLIBC_CRT_DIR/libc-modules.h" "$GLIBC_CRT_DIR/abi-tag.h" "$obj/"
  rd="$("$s/clang" --no-default-config -print-resource-dir)"
  while IFS= read -r line; do
    # shellcheck disable=SC2086 # the table's columns
    glibc_crt_compile "$s/clang" "$rd" "$sysroot" "$src" "$obj" "$cpu" $line
  done < <(glibc_crt_compiles "$cpu")
  while read -r out ins; do
    # shellcheck disable=SC2086
    (cd "$obj" && "$s/ld.lld" -r -o "$out" $ins) || die "glibc-crt: linking $out failed"
  done < <(glibc_crt_links "$cpu")
  for a in $(glibc_crt_files "$cpu"); do
    case "$a" in *.a) ;; *) continue ;; esac
    rm -f "$obj/$a"
    # shellcheck disable=SC2046
    (cd "$obj" && "$s/llvm-ar" rcD "$a" $(glibc_crt_members "$cpu" "$a")) || die "glibc-crt: archiving $a failed"
  done
  want="$(glibc_crt_symtab_files "$s/llvm-readelf" "$sysroot/usr/lib" "$cpu")"
  # A readelf that failed on both trees would make the comparison pass on two empty tables.
  glibc_crt_symtab_sane "$want" || die "glibc-crt: the RPM's crt1.o symbol table lacks a defined global _start (readelf failed?)"
  got="$(glibc_crt_symtab_files "$s/llvm-readelf" "$obj" "$cpu")"
  delta="$(glibc_crt_symtab_diff "$want" "$got")"
  if [ -n "$delta" ]; then
    printf '%s\n' "$delta" | sed 's/^/      glibc-crt symbols: /' >&2
    die "glibc-crt: rebuilt startup objects differ from the RPM's symbols (-RPM +rebuilt)"
  fi
  printf '%s\n' "$want" > "$OUT_DIR/glibc-crt-symbols.txt"
  for f in $(glibc_crt_files "$cpu"); do
    rm -f "$sysroot/usr/lib/$f"
    cp "$obj/$f" "$sysroot/usr/lib/$f"
  done
  glibc_crt_unexempt "$cpu" "$OUT_DIR/glibc-files.txt"
}
