// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
/* SafeStack probe (no bug, no report): an address-taken local array must live on the unsafe stack
 * while the frame stays on the regular stack. Built with -fsanitize=safe-stack it exits 0; built
 * without, the array sits in the regular frame and the probe exits 1 ("safestack: not applied"),
 * which is the canary that the clean case really exercised SafeStack. */
#include <stdint.h>
#include <stdio.h>

#if defined(__has_feature)
#if __has_feature(safe_stack)
#include <sanitizer/safestack_interface.h>
#define SAFESTACK_ON 1
#endif
#endif

__attribute__((noinline)) static int probe(volatile char *sink) {
  char buf[64];
  for (unsigned i = 0; i < sizeof buf; i++) buf[i] = (char)i;
  *sink = buf[sizeof buf - 1];
#ifdef SAFESTACK_ON
  uintptr_t lo = (uintptr_t)__safestack_get_unsafe_stack_bottom();
  uintptr_t hi = (uintptr_t)__safestack_get_unsafe_stack_top();
  uintptr_t a = (uintptr_t)(void *)buf;
  uintptr_t f = (uintptr_t)__builtin_frame_address(0);
  return a >= lo && a < hi && !(f >= lo && f < hi);
#else
  return 0;
#endif
}

int main(void) {
  volatile char sink = 0;
  if (!probe(&sink)) {
    puts("safestack: not applied");
    return 1;
  }
  return 0;
}
