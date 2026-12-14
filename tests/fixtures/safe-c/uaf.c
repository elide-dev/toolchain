// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// Rejected by Safe C's ownership check (ClangIR): use after free (the fork's
// clang/test/Frontend/safe-c-bitfields.c and safe-c-ownership-unions.c: "'x' is used after it
// was freed"; a read is reported as "is read after it was freed").
// expect-error: after it was freed
#include <stdlib.h>

int read_after_free(void) {
  int *_Owned _Nullable p = calloc(1, sizeof *p);
  if (!p)
    return 0;
  free(p);
  return *p;
}
