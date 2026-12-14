// Copyright the Elide Toolchain contributors.
// SPDX-License-Identifier: Apache-2.0 OR MIT
// Compiled with the control-flow flag (or -flto=thin) to prove what check.sh reads.
int probe(int x) { return x + 1; }
