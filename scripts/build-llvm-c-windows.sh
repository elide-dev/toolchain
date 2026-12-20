#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Standalone Windows x64 LLVM C API and object tools, not a Windows sysroot.
# Run from Git Bash in an x64 Visual Studio developer environment.
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT_DIR"
# shellcheck source=scripts/lib/common.sh
source scripts/lib/common.sh
# shellcheck source=versions.env
source versions.env
require_cmd cmake ninja cl.exe cygpath sha256sum tar xz
[[ "${VSCMD_ARG_TGT_ARCH:-}" == x64 ]] || die 'run in a Visual Studio x64 developer command prompt'
# Git Bash can put its own link.exe ahead of the MSVC linker.
PATH="$(dirname "$(command -v cl.exe)"):$PATH"

version=${1:-${INPUT_VERSION:-}}
version=${version#v}
if [[ -z "$version" ]]; then
  version="$TOOLCHAIN_VERSION-dev.$(git rev-parse --short HEAD)"
fi
[[ "$version" =~ ^[0-9]{4}\.[1-9][0-9]?\.[0-9]+([-+][0-9A-Za-z.-]+)?$ ]] || die 'invalid toolchain version'
src=$(cd "${2:-${ELIDE_LLVM_SOURCE:-llvm}}" && pwd)
[[ $(git rev-parse HEAD:llvm) == "$LLVM_REV" && $(git -C "$src" rev-parse HEAD) == "$LLVM_REV" ]] ||
  die 'LLVM checkout, gitlink and versions.env must agree'
[[ -z $(git -C "$src" status --porcelain) ]] || die 'start with clean LLVM sources'
# lld-link uses the multi-format lld binary, which also compiles the Mach-O driver.
[[ -f "$src/libunwind/include/mach-o/compact_unwind_encoding.h" ]] || die 'lld requires the libunwind headers'
export LLVM_DEDUBB=yes
apply_patches llvm "$src"

out="$ROOT_DIR/out/windows-amd64-llvm-c"
build="$out/build"
stage="$out/package/elide-toolchain"
fresh_dir "$out"
mkdir -p "$stage"/{bin,lib,include/llvm/Config,licenses} dist
df -h "$ROOT_DIR"
# Only build the two targets used by the C facade and the named command-line tools.
# The Windows SDK supplies the platform libraries. There are no compression DLLs.
MSYS2_ARG_CONV_EXCL='*' cmake -S "$(cygpath -m "$src/llvm")" -B "$(cygpath -m "$build")" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded \
  -DLLVM_TARGETS_TO_BUILD='X86;AArch64' -DLLVM_ENABLE_PROJECTS=lld \
  -DLLVM_EXTERNAL_PROJECTS=elidellvmc \
  -DLLVM_EXTERNAL_ELIDELLVMC_SOURCE_DIR="$(cygpath -m "$ROOT_DIR/seam/llvm-c/windows")" \
  -DLLVM_PARALLEL_LINK_JOBS=1 -DLLVM_ENABLE_RTTI=ON -DLLVM_ENABLE_EH=ON \
  -DLLVM_BUILD_LLVM_DYLIB=OFF -DLLVM_LINK_LLVM_DYLIB=OFF \
  -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF \
  -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_ENABLE_FFI=OFF \
  -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_HTTPLIB=OFF \
  -DLLVM_INCLUDE_DOCS=OFF -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF \
  -DLLVM_INCLUDE_EXAMPLES=OFF -DLLVM_ENABLE_ASSERTIONS=OFF
tools=(llvm-config llvm-link llvm-mc llvm-nm llvm-objcopy llvm-objdump llvm-readobj llc opt)
cmake --build "$build" --parallel "${JOBS:-4}" --target ElideLLVMC "${tools[@]}" lld
for tool in "${tools[@]}"; do
  cp "$build/bin/$tool.exe" "$stage/bin/"
done
cp "$build/bin/lld.exe" "$stage/bin/lld-link.exe"
cp "$build/elide"/LLVM-C.{dll,lib} "$stage/lib/"
cp -R "$src/llvm/include/llvm-c" "$stage/include/"
if [[ -d "$build/include/llvm-c" ]]; then
  cp -R "$build/include/llvm-c/." "$stage/include/llvm-c/"
fi
cp "$build/include/llvm/Config/"{*.def,llvm-config.h} "$stage/include/llvm/Config/"
cp LICENSE LICENSE-APACHE LICENSE-MIT THIRD_PARTY.md "$stage/"
for project in llvm lld; do
  cp "$src/$project/LICENSE.TXT" "$stage/licenses/$project.txt"
done
printf '{"version":"%s","llvmVersion":"%s","llvmRevision":"%s","target":"x86_64-pc-windows-msvc"}\n' \
  "$version" "$LLVM_VERSION" "$LLVM_REV" > "$stage/manifest.json"
# Release the large build tree before compression, fresh extraction and testing.
rm -rf "$build"
df -h "$ROOT_DIR"
asset="elide-toolchain-$version-windows-amd64-llvm-c.tar.xz"
XZ_OPT='-T2 -6' tar -C "$out/package" -cJf "$ROOT_DIR/dist/$asset" elide-toolchain
(cd dist && sha256sum "$asset" > "$asset.sha256")
bash scripts/verify/llvm-c-windows.sh "$ROOT_DIR/dist/$asset"
