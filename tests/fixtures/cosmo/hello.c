// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// The cosmo add-on's C fixture (scripts/verify/cosmo.sh): prints its compiler family.
#include <stdio.h>

int main(void) {
#if defined(__clang__)
  puts("hello from cosmo C (clang)");
#else
  puts("hello from cosmo C (gcc)");
#endif
  return 0;
}
