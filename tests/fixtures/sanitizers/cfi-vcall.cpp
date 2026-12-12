// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// CFI canary (cfi-vcall): a virtual call through a B * that points at an unrelated A. Under
// -fsanitize=cfi the call traps (SIGILL) before "reached" is printed. Without CFI it is harmless:
// A and B each have one virtual function at vtable slot 0 with the same signature, so b->g() runs
// A::f, and the negative control prints "reached" and exits 0. The pointer travels through a
// volatile integer: an integer-to-pointer cast is not a checked cast, so the trap, if any, is the
// virtual call's (cfi-unrelated-cast would otherwise fire first on a void * or pointer cast).
#include <cstdint>
#include <cstdio>

struct A {
  virtual int f();
};
struct B {
  virtual int g();
};
__attribute__((noinline)) int A::f() { return 1; }
__attribute__((noinline)) int B::g() { return 2; }

int main() {
  A *a = new A;
  volatile std::uintptr_t bits = reinterpret_cast<std::uintptr_t>(a);
  B *b = reinterpret_cast<B *>(bits);
  volatile int r = b->g();
  (void)r;
  std::printf("reached\n");
  return 0;
}
