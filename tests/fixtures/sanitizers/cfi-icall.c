// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
/* CFI canary (cfi-icall): call int f(int) through a pointer of type int (*)(double, double).
   Under -fsanitize=cfi the indirect call traps (SIGILL) before "reached" is printed. Without CFI
   it is harmless on x86-64: the doubles travel in xmm0/xmm1, f reads an unused edi and returns, so
   the negative control prints "reached" and exits 0. The volatile void * hides the target from the
   optimizer. */
#include <stdio.h>

__attribute__((noinline)) int f(int x) { return x + 1; }

int main(void) {
  void *volatile p = (void *)f;
  int (*g)(double, double) = (int (*)(double, double))p;
  volatile int r = g(1.0, 2.0);
  (void)r;
  printf("reached\n");
  return 0;
}
