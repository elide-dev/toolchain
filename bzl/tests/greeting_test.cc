// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// cc_test links its deps dynamically by default: a shared library built with this toolchain.
#include <iostream>

#include "greeting.h"

int main() {
  std::string got = greeting("C++");
  if (got != "hello from C++") {
    std::cerr << "unexpected: " << got << std::endl;
    return 1;
  }
  return 0;
}
