// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
/* Clean use of the mimalloc API. Under a sanitizer add-on libmimalloc.a is the forwarding shim
   (src/mimalloc-sanitizer-shim.c), so these allocations are visible to, and clean under, every
   sanitizer. */
#include <mimalloc.h>
#include <string.h>

int main(void) {
  char *a = mi_malloc(64);
  char *b = mi_zalloc_aligned(128, 64);
  if (!a || !b) return 2;
  memset(a, 1, 64);
  a = mi_realloc(a, 256);
  if (!a) return 2;
  memset(a + 64, 2, 192);
  int ok = a[0] == 1 && a[255] == 2 && b[127] == 0 && mi_usable_size(a) >= 256;
  a = mi_recalloc(a, 96, 160, 2);
  if (!a) return 2;
  ok = ok && a[191] == 2 && a[192] == 0 && a[319] == 0;
  a = (mi_recalloc)(a, 192, 2);
  if (!a) return 2;
  ok = ok && a[191] == 2 && a[383] == 0;
  mi_free(a);
  mi_free(b);
  return ok ? 0 : 1;
}
