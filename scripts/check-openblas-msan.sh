#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Exercise stage 60's C library with an existing Linux amd64 bundle.
set -euo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
TOOLCHAIN_ROOT="$(cd -- "${1:?usage: check-openblas-msan.sh BUNDLE}" && pwd -P)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export ELIDE_OUT_DIR="$work/out" SANITIZER_LAYER=msan
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"
[ "$HOST_OS-$HOST_ARCH" = linux-amd64 ] || die "requires a Linux amd64 host"
t=x86_64-unknown-linux-gnu
cc="$TOOLCHAIN_ROOT/bin/$t-clang"
fixtures="$ROOT_DIR/tests/fixtures/sanitizers"
# Use the base compiler and MSan runtime directly. No installed add-on or allocator override.
"$cc" -O0 -fsanitize=memory "$fixtures/msan.c" -o "$work/canary"
if "$work/canary" >"$work/report" 2>&1 || ! grep -q 'MemorySanitizer: use-of-uninitialized-value' "$work/report"; then
  cat "$work/report" >&2
  die "MSan did not diagnose the uninitialized read"
fi
build_openblas "$t" "$work/install"
for mode in -fno-lto -flto=thin; do
  "$cc" -O2 -g -fsanitize=memory -fsanitize-memory-track-origins -fno-omit-frame-pointer \
    "$mode" -DHAVE_OPENBLAS -I"$work/install/include" "$fixtures/workload.c" \
    "$work/install/lib/libopenblas.a" -lpthread -lm -o "$work/workload"
  "$work/workload"
done
