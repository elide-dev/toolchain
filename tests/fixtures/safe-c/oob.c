// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// Rejected by Safe C: out of bounds through a pointer to one element (the fork's
// clang/test/Sema/safe-c-guidance.c, function `second`).
// expect-error: array subscript on single pointer 'p' must use a constant index of 0
void second(int *p) {
  p[1] = 0;
}
