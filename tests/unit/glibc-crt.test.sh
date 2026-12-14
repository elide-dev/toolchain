#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# scripts/lib/glibc-crt.sh: the rebuilt glibc 2.17 startup objects (issue #78). No compiler: the
# table, the SRPM patch order, the exemption rewrite and the symbol-table normalisation are pure.
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 ELIDE_OUT_DIR="$T/out"
export ELIDE_HOST_OS ELIDE_HOST_ARCH ELIDE_OUT_DIR
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"

# --- the table ----------------------------------------------------------------------------------
files="crt1.o Scrt1.o gcrt1.o Mcrt1.o crti.o crtn.o libc_nonshared.a libpthread_nonshared.a"
assert_eq "$(glibc_crt_files x86_64 | paste -sd' ' -)" "$files"
assert_eq "$(glibc_crt_files aarch64 | paste -sd' ' -)" "$files"
# The RPMs' own member lists (llvm-ar t on glibc-devel-2.17-326.el7_9.3), in order.
assert_eq "$(glibc_crt_members x86_64 libc_nonshared.a | paste -sd' ' -)" \
  "elf-init.oS atexit.oS at_quick_exit.oS stat.oS fstat.oS lstat.oS stat64.oS fstat64.oS lstat64.oS fstatat.oS fstatat64.oS mknod.oS mknodat.oS warning-nop.oS stack_chk_fail_local.oS"
assert_eq "$(glibc_crt_members aarch64 libc_nonshared.a | paste -sd' ' -)" \
  "elf-init.oS __read_tp.oS atexit.oS at_quick_exit.oS stat.oS fstat.oS lstat.oS stat64.oS fstat64.oS lstat64.oS fstatat.oS fstatat64.oS mknod.oS mknodat.oS warning-nop.oS stack_chk_fail_local.oS"
assert_eq "$(glibc_crt_members x86_64 libpthread_nonshared.a)" "pthread_atfork.oS"
assert_eq "$(glibc_crt_members aarch64 crt1.o)" ""
assert_eq "$(glibc_crt_links x86_64 | paste -sd';' -)" \
  "crt1.o start.o abi-note.o init.o;Scrt1.o start.os abi-note.o init.o;gcrt1.o crt1.o gmon-start.o"
# Every archive member and every link input is compiled for that CPU.
for cpu in x86_64 aarch64; do
  objs=" $(glibc_crt_compiles "$cpu" | awk '{print $1}' | paste -sd' ' -) "
  for a in libc_nonshared.a libpthread_nonshared.a; do
    for m in $(glibc_crt_members "$cpu" "$a"); do assert_contains "$objs" " $m " "$cpu $a member $m"; done
  done
  while read -r out ins; do
    for m in $ins; do
      case "$objs $(glibc_crt_links "$cpu" | awk '{print $1}' | paste -sd' ' -) " in *" $m "*) ;; *) _fail "$cpu $out input $m not built" ;; esac
    done
  done < <(glibc_crt_links "$cpu")
done
assert_eq "$(glibc_crt_compiles x86_64 | grep -c __read_tp)" "0"
assert_eq "$(glibc_crt_compiles aarch64 | awk '$1 == "__read_tp.oS" {print $2, $3, $4, $5}')" \
  "csu S.oS libc sysdeps/unix/sysv/linux/aarch64/__read_tp.S"
assert_eq "$(glibc_crt_compiles aarch64 | awk '$1 == "start.os" {print $5}')" "sysdeps/aarch64/start.S"
assert_eq "$(glibc_crt_compiles x86_64 | awk '$1 == "crti.o" {print $5}')" "sysdeps/x86_64/crti.S"
assert_eq "$(glibc_crt_compiles x86_64 | awk '$1 == "pthread_atfork.oS" {print $4}')" "libpthread"
assert_eq "$(glibc_crt_compiles x86_64 | awk '$1 == "Mcrt1.o" {print $5}')" "-"
assert_fails glibc_crt_files riscv64

# --- sysdirs: comments dropped, first and last entries as in the CentOS build.log ---------------
assert_eq "$(glibc_crt_sysdirs x86_64 | head -1)" "sysdeps/unix/sysv/linux/x86_64/64/nptl"
assert_eq "$(glibc_crt_sysdirs x86_64 | tail -1)" "rtkaio"
assert_eq "$(glibc_crt_sysdirs aarch64 | head -1)" "sysdeps/unix/sysv/linux/aarch64/nptl"
assert_eq "$(glibc_crt_sysdirs aarch64 | tail -1)" "nptl"
assert_eq "$(glibc_crt_sysdirs aarch64 | grep -c '^#')" "0"

# --- compile flags per flavor -------------------------------------------------------------------
f="$(glibc_crt_flavor_flags x86_64 c.oS | paste -sd' ' -)"
assert_contains "$f" "-fPIC -DPIC -DLIBC_NONSHARED=1"
assert_contains "$f" "-fcf-protection=full"
assert_contains "$f" "-fno-stack-protector"
assert_contains "$f" "-mtune=generic"
assert_not_contains "$f" "-flto"
f="$(glibc_crt_flavor_flags aarch64 c.o | paste -sd' ' -)"
assert_contains "$f" "-fno-pic"
assert_contains "$f" "-mbranch-protection=standard"
assert_not_contains "$f" "-DPIC"
assert_not_contains "$f" "-mtune=generic"
f="$(glibc_crt_flavor_flags x86_64 S.os | paste -sd' ' -)"
assert_contains "$f" "-DPIC -DSHARED"
assert_contains "$f" "-DASSEMBLER"
assert_contains "$f" "gnu-property.h"
assert_contains "$f" "-fcf-protection=full"
assert_not_contains "$f" "-std=gnu99"
f="$(glibc_crt_flavor_flags aarch64 S.oS | paste -sd' ' -)"
assert_contains "$f" "-DPIC -DLIBC_NONSHARED=1"
assert_not_contains "$f" "-DSHARED"
assert_fails glibc_crt_flavor_flags x86_64 c.os

# --- SRPM %prep patch order ---------------------------------------------------------------------
cat > "$T/glibc.spec" <<'EOF'
Patch0001: glibc-one.patch
Patch2: glibc-two.patch
Patch0003: glibc-arm.patch
Patch20671: glibc-RHEL-31803.patch
Patch0005: glibc-unused.patch
%description
%patch0001 -p1
%prep
%setup -q -n %{glibcsrcdir} -b1
%patch2 -p1
%patch0001 -p1
%ifarch %{arm}
%patch0003 -p1
%endif
%patch -P 20671 -p1
if md5sum -c %{SOURCE2}; then
%if %{buildpower6}
rm -f sysdeps/powerpc/powerpc32/power4/hp-timing.[ch]
%endif
%build
%patch0005 -p1
EOF
assert_eq "$(glibc_srpm_patches "$T/glibc.spec" | paste -sd' ' -)" "glibc-two.patch glibc-one.patch glibc-RHEL-31803.patch"
printf '%s\n' 'Patch1: a.patch' '%prep' '%patch1 -p0' '%build' > "$T/p0.spec"
assert_fails glibc_srpm_patches "$T/p0.spec"
printf '%s\n' 'Patch1: a.patch' '%prep' '%if 0%{?rhel}' '%patch1 -p1' '%endif' '%build' > "$T/if.spec"
assert_fails glibc_srpm_patches "$T/if.spec"
printf '%s\n' '%prep' '%patch9 -p1' '%build' > "$T/missing.spec"
assert_fails glibc_srpm_patches "$T/missing.spec"
printf '%s\n' 'Patch1: a.patch' '%prep' '%ifarch x86_64' '%patch1 -p1' '%endif' '%build' > "$T/x86.spec"
assert_fails glibc_srpm_patches "$T/x86.spec"

# --- exemption list: the rebuilt files are ours, everything else stays glibc's ------------------
printf '%s\n' usr/include/stdio.h usr/lib/Mcrt1.o usr/lib/Scrt1.o usr/lib/crt1.o usr/lib/crti.o \
  usr/lib/crtn.o usr/lib/gcrt1.o usr/lib/libc.a usr/lib/libc.so usr/lib/libc_nonshared.a \
  usr/lib/libpthread_nonshared.a usr/lib/libpthread.a > "$T/glibc-files.txt"
glibc_crt_unexempt x86_64 "$T/glibc-files.txt"
assert_eq "$(paste -sd' ' "$T/glibc-files.txt")" "usr/include/stdio.h usr/lib/libc.a usr/lib/libc.so usr/lib/libpthread.a"
glibc_crt_unexempt x86_64 "$T/glibc-files.txt"   # idempotent
assert_eq "$(paste -sd' ' "$T/glibc-files.txt")" "usr/include/stdio.h usr/lib/libc.a usr/lib/libc.so usr/lib/libpthread.a"
assert_fails glibc_crt_unexempt x86_64 "$T/absent.txt"

# --- symbol tables: globals only, _GLOBAL_OFFSET_TABLE_ ignored, per archive member -------------
cat > "$T/ar.txt" <<'EOF'
File: /x/usr/lib/libc_nonshared.a(elf-init.oS)

Symbol table '.symtab' contains 6 entries:
   Num:    Value          Size Type    Bind   Vis       Ndx Name
     0: 0000000000000000     0 NOTYPE  LOCAL  DEFAULT   UND
     1: 0000000000000000     0 SECTION LOCAL  DEFAULT     1 .text
     2: 0000000000000070     2 FUNC    GLOBAL DEFAULT     1 __libc_csu_fini
     3: 0000000000000000     0 NOTYPE  GLOBAL DEFAULT   UND _GLOBAL_OFFSET_TABLE_
     4: 0000000000000000   101 FUNC    GLOBAL DEFAULT     1 __libc_csu_init
     5: 0000000000000000     0 NOTYPE  GLOBAL DEFAULT   UND _init
File: /x/usr/lib/libc_nonshared.a(atexit.oS)

Symbol table '.symtab' contains 4 entries:
   Num:    Value          Size Type    Bind   Vis       Ndx Name
     0: 0000000000000000     0 NOTYPE  LOCAL  DEFAULT   UND
     1: 0000000000000000     0 NOTYPE  WEAK   HIDDEN    UND __dso_handle
     2: 0000000000000000    16 FUNC    GLOBAL HIDDEN      1 atexit
     3: 0000000000000000     0 NOTYPE  LOCAL  DEFAULT     1 called.4239
EOF
assert_eq "$(glibc_crt_symtab libc_nonshared.a < "$T/ar.txt")" "libc_nonshared.a(atexit.oS) __dso_handle WEAK HIDDEN UND NOTYPE
libc_nonshared.a(atexit.oS) atexit GLOBAL HIDDEN DEF FUNC
libc_nonshared.a(elf-init.oS) __libc_csu_fini GLOBAL DEFAULT DEF FUNC
libc_nonshared.a(elf-init.oS) __libc_csu_init GLOBAL DEFAULT DEF FUNC
libc_nonshared.a(elf-init.oS) _init GLOBAL DEFAULT UND NOTYPE"
cat > "$T/obj.txt" <<'EOF'

Symbol table '.symtab' contains 4 entries:
   Num:    Value          Size Type    Bind   Vis       Ndx Name
     0: 0000000000000000     0 NOTYPE  LOCAL  DEFAULT   UND
     1: 0000000000000000     0 NOTYPE  WEAK   DEFAULT     2 data_start
     2: 0000000000000000     0 FUNC    GLOBAL DEFAULT     1 _start
     3: 0000000000000000     0 NOTYPE  GLOBAL DEFAULT   UND main
EOF
assert_eq "$(glibc_crt_symtab crt1.o < "$T/obj.txt")" "crt1.o _start GLOBAL DEFAULT DEF FUNC
crt1.o data_start WEAK DEFAULT DEF NOTYPE
crt1.o main GLOBAL DEFAULT UND NOTYPE"
# An object with no global symbols (crtn.o) still contributes a line, so a lost file shows.
printf '\nSymbol table %s contains 1 entries:\n     0: 0000000000000000     0 NOTYPE  LOCAL  DEFAULT   UND \n' "'.symtab'" > "$T/empty.txt"
assert_eq "$(glibc_crt_symtab crtn.o < "$T/empty.txt")" "crtn.o -"
assert_eq "$(glibc_crt_symtab Mcrt1.o < /dev/null)" "Mcrt1.o -"   # no .symtab at all

# --- symbol-table comparison: identical passes, any drift names the symbol ----------------------
exp="crt1.o _start GLOBAL DEFAULT DEF FUNC
crt1.o main GLOBAL DEFAULT UND NOTYPE"
assert_eq "$(glibc_crt_symtab_diff "$exp" "$exp")" ""
assert_contains "$(glibc_crt_symtab_diff "$exp" "crt1.o _start GLOBAL DEFAULT DEF FUNC")" "-crt1.o main GLOBAL DEFAULT UND NOTYPE"
assert_contains "$(glibc_crt_symtab_diff "$exp" "$exp
crt1.o abort GLOBAL DEFAULT UND NOTYPE")" "+crt1.o abort GLOBAL DEFAULT UND NOTYPE"
# The reference table must hold crt1.o's defined global _start before it is compared: a readelf
# that failed on both trees would otherwise pass on two empty tables.
assert_ok glibc_crt_symtab_sane "$exp"
assert_ok glibc_crt_symtab_sane "crt1.o _start GLOBAL HIDDEN DEF FUNC"
assert_fails glibc_crt_symtab_sane ""
assert_fails glibc_crt_symtab_sane "crt1.o -
crti.o -"
assert_fails glibc_crt_symtab_sane "crt1.o missing"
assert_fails glibc_crt_symtab_sane "crt1.o _start GLOBAL DEFAULT UND NOTYPE"
assert_fails glibc_crt_symtab_sane "Scrt1.o _start GLOBAL DEFAULT DEF FUNC"
body="$(sed -n '/^build_glibc_crt()/,/^}/p' "$ROOT_DIR/scripts/lib/glibc-crt.sh")"
# shellcheck disable=SC2016 # literal source text
assert_contains "$body" 'glibc_crt_symtab_sane "$want" || die'
# shellcheck disable=SC2016 # literal source text
assert_contains "$body" 'srpm="$(fetch_glibc_srpm)" || die'
# glibc_crt_prepare: an SRPM that does not extract is fatal, with a message.
printf 'not an rpm' > "$T/bogus.src.rpm"
out="$( (glibc_crt_prepare "$T/bogus.src.rpm" "$T/prep") 2>&1)"; rc=$?
assert_eq "$rc" "1" "a bad SRPM is fatal"
assert_contains "$out" "ERROR: cannot extract the glibc SRPM $T/bogus.src.rpm"

finish
