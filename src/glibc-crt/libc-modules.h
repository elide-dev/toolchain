/* Copyright the Elide Toolchain contributors.
 * SPDX-License-Identifier: Apache-2.0 OR MIT
 *
 * Stand-in for the libc-modules.h glibc 2.17 generates with scripts/gen-libc-modules.awk: the
 * Makeconfig built-modules first, then MODULE_LIBS_BEGIN, then the shared libraries of a Linux
 * build (ld is spelled rtld). Only distinctness and the order around MODULE_LIBS_BEGIN matter
 * (IS_IN, IS_IN_LIB in include/libc-symbols.h); the numbers are not part of any ABI. */
#define MODULE_iconvprogs 1
#define MODULE_iconvdata 2
#define MODULE_ldconfig 3
#define MODULE_lddlibc4 4
#define MODULE_libmemusage 5
#define MODULE_libSegFault 6
#define MODULE_libpcprofile 7
#define MODULE_librpcsvc 8
#define MODULE_locale_programs 9
#define MODULE_memusagestat 10
#define MODULE_nonlib 11
#define MODULE_nscd 12
#define MODULE_extramodules 13
#define MODULE_libnldbl 14
#define MODULE_libsupport 15
#define MODULE_LIBS_BEGIN 16
#define MODULE_libm 17
#define MODULE_libc 18
#define MODULE_rtld 19
#define MODULE_libdl 20
#define MODULE_libutil 21
#define MODULE_libresolv 22
#define MODULE_libnss_files 23
#define MODULE_libnss_dns 24
#define MODULE_libnss_compat 25
#define MODULE_libnss_nis 26
#define MODULE_libnss_nisplus 27
#define MODULE_libnss_db 28
#define MODULE_libnsl 29
#define MODULE_libcrypt 30
#define MODULE_libBrokenLocale 31
#define MODULE_librt 32
#define MODULE_libanl 33
#define MODULE_libpthread 34
#define MODULE_libthread_db 35
#define MODULE_libcidn 36
