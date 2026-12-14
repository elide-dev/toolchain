// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// Rejected by Safe C++: a reference to a local outlives it (the fork's
// clang/test/SemaCXX/safe-cxx-flow-checks-after-error.cpp, function `after`).
// expect-error: stack memory associated with local variable 'local' is returned
const int &after() {
  int local = 2;
  const int &r = local;
  return r;
}
