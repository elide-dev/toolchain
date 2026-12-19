// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// The C bindings use 64-bit pointers and size_t. Windows long is still 32 bits.
#include <cstddef>
#include <llvm-c/Core.h>

static_assert(sizeof(void *) == 8 && sizeof(size_t) == 8);
static_assert(sizeof(LLVMBool) == 4 && sizeof(long) == 4);
