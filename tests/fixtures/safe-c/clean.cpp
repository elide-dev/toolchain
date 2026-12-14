// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// Accepted by Safe C++ (scripts/verify/safe-c.sh) through the bundle's libc++ headers.
#include <string>
#include <vector>

int main() {
  std::vector<int> v{1, 2, 3};
  int s = 0;
  for (int x : v)
    s += x;
  std::string t = "ok";
  return s == 6 && t.size() == 2 ? 0 : 1;
}
