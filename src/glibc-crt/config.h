/* Copyright the Elide Toolchain contributors.
 * SPDX-License-Identifier: Apache-2.0 OR MIT
 *
 * Stand-in for the config.h that glibc 2.17's configure writes, limited to what the startup
 * objects and the *_nonshared.a members read. Values are the ones CentOS 7.9's own build
 * (glibc-2.17-326.el7_9, build.log configure output) chose for x86_64 and aarch64. */
#ifndef ELIDE_GLIBC_CRT_CONFIG_H
#define ELIDE_GLIBC_CRT_CONFIG_H

#if !defined __ASSEMBLER__ && !defined __OPTIMIZE__
# error "glibc cannot be compiled without optimization"
#endif

#define HAVE_ASM_WEAK_DIRECTIVE 1
#define HAVE_ASM_CFI_DIRECTIVES 1
#define HAVE_ASM_SET_DIRECTIVE 1
#define HAVE_ASM_UNIQUE_OBJECT 1
#define HAVE_ASM_PREVIOUS_DIRECTIVE 1
#define DO_VERSIONING 1
#define HAVE_Z_COMBRELOC 1
#define HAVE_FORCED_UNWIND 1
#define NO_CTORS_DTORS_SECTIONS 1
#define HAVE_IFUNC 1
#define USE_NSCD 1
#define USE_LDCONFIG 1
#define HAVE_STRERROR 1
#define HAVE_REGEX 1
#define HAVE_PT_CHOWN 0
#define PKGVERSION "(GNU libc) "
#define REPORT_BUGS_TO "<http://www.gnu.org/software/libc/bugs.html>"

#if defined __x86_64__
# define PI_STATIC_AND_HIDDEN 1
# define HAVE_BUILTIN_MEMSET 1
# define USE_MULTIARCH 1
# define ENABLE_LOCK_ELISION 1
# define HAVE_SSE4_SUPPORT 1
# define HAVE_AVX_SUPPORT 1
# define HAVE_SSE2AVX_SUPPORT 1
# define HAVE_FMA4_SUPPORT 1
/* --enable-kernel=2.6.32 */
# define __LINUX_KERNEL_VERSION 0x020620
# define __ABI_TAG_VERSION 2,6,32
#elif defined __aarch64__
/* arch_minimum_kernel=3.7.0 (sysdeps/unix/sysv/linux/aarch64/configure) wins over 2.6.32. */
# define __LINUX_KERNEL_VERSION 0x030700
# define __ABI_TAG_VERSION 3,7,0
#else
# error "glibc-crt: x86_64 and aarch64 only"
#endif

#endif
