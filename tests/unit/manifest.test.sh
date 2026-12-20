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
export ENABLED_COMPONENTS="zlib-ng zstd libjpeg-turbo openblas aws-lc"

m="$(python3 "$ROOT_DIR/scripts/gen-manifest.py" manifest)"
q() { printf '%s' "$m" | python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
assert_eq "$(q 'd["name"]')" "elide-toolchain"
assert_eq "$(q 'd["version"]')" "$TOOLCHAIN_VERSION"
assert_eq "$(q 'd["host"]["glibcFloor"]')" "$GLIBC_FLOOR"
assert_eq "$(q 'd["llvmMajor"]')" "$LLVM_MAJOR"
assert_eq "$(q '" ".join(t["triple"] for t in d["targets"])')" "x86_64-unknown-linux-musl x86_64-unknown-linux-gnu"
assert_eq "$(q '[t["libcVersion"] for t in d["targets"] if t["libc"]=="glibc"][0]')" "$GLIBC_FLOOR"
assert_eq "$(q '" ".join(d["enabledComponents"])')" "zlib-ng zstd libjpeg-turbo openblas aws-lc"
assert_eq "$(q 'd["components"]["libjpeg-turbo"]["version"]')" "$LIBJPEG_TURBO_VERSION"
assert_eq "$(q 'd["components"]["openblas"]["version"]')" "$OPENBLAS_VERSION"
assert_eq "$(q 'd["components"]["llvm"]["version"]')" "$LLVM_VERSION"
assert_eq "$(q '"safe-c" in d["components"]')" "False" "the Safe C add-on is not a bundle component"
assert_eq "$(q 'd["rust"]["toolchain"], d["rust"]["host"], " ".join(d["rust"]["targets"])')" "$(cat "$ROOT_DIR/rustversion") x86_64-unknown-linux-gnu x86_64-unknown-linux-musl x86_64-unknown-linux-gnu"
assert_eq "$(q 'd["buildTools"]["bmake"]["version"], d["buildTools"]["ninja"]["version"], d["buildTools"]["pkgconf"]["version"]')" "$BMAKE_VERSION $NINJA_VERSION $PKGCONF_VERSION"
assert_eq "$(q 'd["features"]["memprof"]["runtimeTargets"]')" "['x86_64-unknown-linux-gnu']"
assert_eq "$(q 'd["features"]["elideallocShim"]["backends"]["x86_64-unknown-linux-gnu"]')" "mimalloc"
assert_eq "$(q 'd["features"]["elideallocShim"]["abi"]')" "1"
assert_eq "$(q 'd["features"]["propeller"]["tool"]')" "bin/generate_propeller_profiles"
assert_eq "$(q 'd["features"]["dedubb"]["codegen"]')" "True"
assert_eq "$(q 'd["features"]["fatLto"]["driverDefault"], d["features"]["fatLto"]["linkFlag"]')" "True -Wl,--fat-lto-objects"
assert_eq "$(q 'all("-linux-" in t for t in d["features"]["fatLto"]["targets"])')" "True"
assert_eq "$(q '" ".join(d["features"]["wasm"]["targets"]), d["features"]["wasm"]["linker"], d["features"]["wasm"]["sysroot"]')" "$WASM_TARGETS bin/wasm-ld external"
assert_eq "$(q 'd["features"]["wasm"]["builtins"]["wasm32-unknown-wasip1"]')" "lib/clang/$LLVM_MAJOR/lib/wasm32-unknown-wasip1/libclang_rt.builtins.a"
assert_eq "$(q '"flang" in d["features"]')" "False" "flang feature omitted when BUILD_FLANG=no"
assert_eq "$(BUILD_FLANG=yes python3 "$ROOT_DIR/scripts/gen-manifest.py" manifest | python3 -c 'import json,sys; f=json.load(sys.stdin)["features"]["flang"]; print(f["tool"], f["modules"], f["runtimes"]["x86_64-unknown-linux-gnu"])')" "bin/flang include/flang lib/clang/$LLVM_MAJOR/lib/x86_64-unknown-linux-gnu/libflang_rt.runtime.a"
assert_eq "$(BUILD_FLANG=yes ELIDE_HOST_OS=darwin ELIDE_HOST_ARCH=arm64 ALL_TARGETS=arm64-apple-darwin HOST_OS=darwin HOST_ARCH=arm64 python3 "$ROOT_DIR/scripts/gen-manifest.py" manifest | python3 -c 'import json,sys; f=json.load(sys.stdin)["features"]["flang"]; print(f["tool"], f["modules"], f["runtimes"]["arm64-apple-darwin"])')" "bin/flang include/flang lib/clang/$LLVM_MAJOR/lib/darwin/libflang_rt.runtime.a"
assert_eq "$(BUILD_PROPELLER=no LLVM_DEDUBB=no MUSL_USE_MIMALLOC=no python3 "$ROOT_DIR/scripts/gen-manifest.py" manifest | python3 -c 'import json,sys; f=json.load(sys.stdin)["features"]; print("propeller" in f, "dedubb" in f, f["elideallocShim"]["backends"]["x86_64-unknown-linux-musl"])')" "False False forward"

s="$(python3 "$ROOT_DIR/scripts/gen-manifest.py" sbom)"
names="$(printf '%s' "$s" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["bomFormat"]=="CycloneDX" and d["specVersion"]=="1.6"; print(" ".join(sorted(c["name"] for c in d["components"])))')"
assert_eq "$names" "aws-lc bmake clangd glibc libjpeg-turbo llvm mimalloc musl ninja openblas pkgconf rust zlib-ng zstd"
assert_eq "$(printf '%s' "$s" | python3 -c 'import json,sys; c=next(c for c in json.load(sys.stdin)["components"] if c["name"]=="libjpeg-turbo"); print(c["version"], c["purl"], c["licenses"][0]["expression"])')" "$LIBJPEG_TURBO_VERSION pkg:github/libjpeg-turbo/libjpeg-turbo@$LIBJPEG_TURBO_VERSION IJG AND BSD-3-Clause AND Zlib"
assert_eq "$(printf '%s' "$s" | python3 -c 'import json,sys; c=next(c for c in json.load(sys.stdin)["components"] if c["name"]=="openblas"); print(c["version"], c["purl"], c["licenses"][0]["expression"])')" "$OPENBLAS_VERSION pkg:github/openmathlib/openblas@v$OPENBLAS_VERSION BSD-3-Clause AND BSD-3-Clause-Open-MPI"
assert_eq "$(printf '%s' "$s" | python3 -c 'import json,sys; c=next(c for c in json.load(sys.stdin)["components"] if c["name"]=="rust"); print(c["version"], c["purl"])')" "$RUST_VERSION pkg:github/rust-lang/rust@$RUST_REV"
assert_eq "$(printf '%s' "$s" | python3 -c 'import json,sys; c=next(c for c in json.load(sys.stdin)["components"] if c["name"]=="clangd"); print(c["version"], c["licenses"][0]["expression"])')" "$LLVM_VERSION Apache-2.0 WITH LLVM-exception"
assert_eq "$(BUILD_FLANG=yes python3 "$ROOT_DIR/scripts/gen-manifest.py" sbom | python3 -c 'import json,sys; c=next(c for c in json.load(sys.stdin)["components"] if c["name"]=="flang"); print(c["version"], c["licenses"][0]["expression"])')" "$LLVM_VERSION Apache-2.0 WITH LLVM-exception"

ELIDE_HOST_OS=darwin ELIDE_HOST_ARCH=arm64 ALL_TARGETS=arm64-apple-darwin HOST_OS=darwin HOST_ARCH=arm64 \
  python3 "$ROOT_DIR/scripts/gen-manifest.py" sbom | python3 -c 'import json,sys; n={c["name"] for c in json.load(sys.stdin)["components"]}; assert "glibc" not in n and "musl" not in n' \
  && ASSERTIONS=$((ASSERTIONS+1))
# shellcheck disable=SC2181
[ $? -eq 0 ] || _fail "darwin sbom excludes libcs"

rm -rf "$T"
finish
