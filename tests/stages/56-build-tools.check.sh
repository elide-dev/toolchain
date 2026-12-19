#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"

for b in bmake ninja pkgconf; do
  assert_file "$BUNDLE_DIR/bin/$b"
  assert_ok test -x "$BUNDLE_DIR/bin/$b"
done
assert_file "$BUNDLE_DIR/share/mk/sys.mk"
for lic in \
  bmake/LICENSE bmake/NOTICE.mk \
  ninja/COPYING ninja/LICENSE.rapidhash ninja/LICENSE.emhash \
  pkgconf/COPYING pkgconf/LICENSE.getopt_long; do
  assert_file "$BUNDLE_DIR/share/elide-toolchain/licenses/$lic"
done
assert_eq "$("$BUNDLE_DIR/bin/bmake" -V MAKE_VERSION)" "$BMAKE_VERSION" "bmake version"
assert_eq "$("$BUNDLE_DIR/bin/ninja" --version)" "$NINJA_VERSION" "ninja version"
assert_eq "$("$BUNDLE_DIR/bin/pkgconf" --version)" "$PKGCONF_VERSION" "pkgconf version"
finish
