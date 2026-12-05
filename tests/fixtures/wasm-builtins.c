// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// Freestanding WebAssembly probe: the 128-bit division is a call to compiler-rt's __udivti3.

__attribute__((export_name("divide")))
unsigned long long divide(unsigned long long hi, unsigned long long lo, unsigned long long d) {
  unsigned __int128 n = ((unsigned __int128)hi << 64) | lo;
  return (unsigned long long)(n / d);
}
