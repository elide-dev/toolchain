#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"
T="$(mktemp -d)"
ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 ELIDE_OUT_DIR="$T/out"
export ELIDE_HOST_OS ELIDE_HOST_ARCH ELIDE_OUT_DIR
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"

# The shipped LLVM and the from-source stage 1 both take the backends from LLVM_TARGETS.
assert_contains ";$LLVM_TARGETS;" ";WebAssembly;" "LLVM_TARGETS has WebAssembly"
assert_eq "$WASM_TARGETS" "wasm32-unknown-wasip1"
for f in 10-llvm-stage1 40-llvm-stage2; do
  # shellcheck disable=SC2016 # literal source text
  assert_contains "$(cat "$ROOT_DIR/scripts/stages/$f.sh")" '-DLLVM_TARGETS_TO_BUILD="$LLVM_TARGETS"' "$f builds LLVM_TARGETS"
done

# build_wasm_builtins against a fake cmake that logs its arguments and installs the archive.
mkdir -p "$T/bin"
cat > "$T/bin/cmake" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$T/calls"
if [ "\$1" = --install ] && [ -z "\${FAKE_NO_INSTALL:-}" ]; then
  mkdir -p "$BUNDLE_DIR/lib/clang/$LLVM_MAJOR/lib/wasm32-unknown-wasip1"
  : > "$BUNDLE_DIR/lib/clang/$LLVM_MAJOR/lib/wasm32-unknown-wasip1/libclang_rt.builtins.a"
fi
EOF
chmod +x "$T/bin/cmake"
# shellcheck source=scripts/stages/30-runtimes.sh
source "$ROOT_DIR/scripts/stages/30-runtimes.sh"
PATH="$T/bin:$PATH" USE_CCACHE=no USE_SCCACHE=no build_wasm_builtins wasm32-unknown-wasip1 /s1/bin
mapfile -t calls < "$T/calls"
assert_eq "${#calls[@]}" 3 "configure, build, install"
c="${calls[0]} "
for o in -DCMAKE_SYSTEM_NAME=Generic -DCMAKE_C_COMPILER=/s1/bin/clang -DCMAKE_AR=/s1/bin/llvm-ar \
    -DCMAKE_C_COMPILER_TARGET=wasm32-unknown-wasip1 -DCMAKE_ASM_COMPILER_TARGET=wasm32-unknown-wasip1 \
    "-DCMAKE_SYSROOT=$BUILD_DIR/runtimes/wasm32-unknown-wasip1/builtins/empty-sysroot" \
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY "-DCMAKE_INSTALL_PREFIX=$BUNDLE_DIR" \
    -DLLVM_ENABLE_RUNTIMES=compiler-rt -DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=ON \
    "-DCOMPILER_RT_INSTALL_PATH:STRING=lib/clang/$LLVM_MAJOR" -DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON \
    -DCOMPILER_RT_BAREMETAL_BUILD=ON -DCOMPILER_RT_HAS_FPIC_FLAG=OFF -DCOMPILER_RT_BUILD_BUILTINS=ON; do
  assert_contains "$c" " $o " "wasm builtins: $o"
done
for o in CRT PROFILE SANITIZERS XRAY LIBFUZZER MEMPROF ORC CTX_PROFILE GWP_ASAN; do
  assert_contains "$c" " -DCOMPILER_RT_BUILD_$o=OFF " "wasm builtins only: $o off"
done
assert_not_contains "$c" "-fPIC" "no -fPIC"
assert_ok test -d "$BUILD_DIR/runtimes/wasm32-unknown-wasip1/builtins/empty-sysroot"
assert_eq "${calls[2]}" "--install $BUILD_DIR/runtimes/wasm32-unknown-wasip1/builtins" "installs into the bundle prefix"
rm -rf "$BUNDLE_DIR/lib/clang"
assert_fails env PATH="$T/bin:$PATH" FAKE_NO_INSTALL=1 USE_CCACHE=no USE_SCCACHE=no \
  bash -c "source '$ROOT_DIR/scripts/lib/env.sh'; source '$ROOT_DIR/scripts/stages/30-runtimes.sh'; build_wasm_builtins wasm32-unknown-wasip1 /s1/bin"

# Both OSes run stage 30 for the wasm builtins; only Linux builds the native runtimes there.
s30="$(cat "$ROOT_DIR/scripts/stages/30-runtimes.sh")"
assert_not_contains "$s30" "stage_applies()" "stage 30 applies on macOS too"
# shellcheck disable=SC2016 # literal source text
assert_contains "$s30" 'build_wasm_builtins "$t" "$BUNDLE_DIR/bin"' "macOS builds with the bundle clang"
# shellcheck disable=SC2016 # literal source text
assert_contains "$s30" 'build_wasm_builtins "$t" "$STAGE1_DIR/bin"' "Linux builds with stage-1 clang"

rm -rf "$T"
finish
