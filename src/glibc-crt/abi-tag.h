/* Copyright the Elide Toolchain contributors.
 * SPDX-License-Identifier: Apache-2.0 OR MIT
 *
 * What csu/Makefile derives from glibc's abi-tags for *-*-linux*: OS 0 (Linux). The version comes
 * from config.h (the configured minimum kernel), as in the CentOS build. */
#define __ABI_TAG_OS 0
#ifndef __ABI_TAG_VERSION
# define __ABI_TAG_VERSION 2,0,0
#endif
