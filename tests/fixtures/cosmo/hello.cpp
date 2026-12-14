// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// The cosmo add-on's C++ fixture (scripts/verify/cosmo.sh): libc++ containers, strings and
// exceptions through cosmocc's libcxx.
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

int main() {
  std::vector<std::string> words{"hello", "from", "cosmo", "C++"};
  std::string line;
  for (const auto &w : words) line += (line.empty() ? "" : " ") + w;
#if defined(__clang__)
  line += " (clang)";
#else
  line += " (gcc)";
#endif
  try {
    throw std::runtime_error(line);
  } catch (const std::exception &e) {
    std::cout << e.what() << std::endl;
  }
  return 0;
}
