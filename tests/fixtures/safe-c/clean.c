// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// Accepted by Safe C (scripts/verify/safe-c.sh): an owned, checked allocation, used and freed once,
// through the bundle's libc headers.
#include <stdio.h>
#include <stdlib.h>

int main(void) {
  int *_Owned _Nullable p = malloc(sizeof *p);
  if (!p)
    return 1;
  *p = 6;
  int v = *p;
  free(p);
  return puts(v == 6 ? "ok" : "bad") < 0;
}
