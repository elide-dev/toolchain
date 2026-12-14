// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
#include <iostream>
#include <string>
#include <vector>

int main() {
  std::vector<std::string> words{"hello", "from", "C++"};
  std::string line;
  for (const auto &w : words) line += (line.empty() ? "" : " ") + w;
  std::cout << line << std::endl;
  return 0;
}
