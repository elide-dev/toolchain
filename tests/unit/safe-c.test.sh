#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# The Safe C add-on (docs/safe-c.md): front-end argument construction against a fake clang, the
# refusals, triple selection by invoked name, relocation under a path with a space, and the
# stage/packaging helpers. No compiler is built or run.
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 ELIDE_OUT_DIR="$T/out" TOOLCHAIN_VERSION=2026.12.9
export ELIDE_HOST_OS ELIDE_HOST_ARCH ELIDE_OUT_DIR TOOLCHAIN_VERSION
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"
G=x86_64-unknown-linux-gnu M=x86_64-unknown-linux-musl

# --- helpers ------------------------------------------------------------------------------------
assert_eq "$(safe_c_default_triple)" "$G"
assert_eq "$(ALL_TARGETS=arm64-apple-darwin safe_c_default_triple)" "arm64-apple-darwin"
assert_eq "$(safe_c_asset_name)" "elide-toolchain-2026.12.9-linux-amd64-safe-c.tar.xz"
assert_eq "$(safe_c_frontends | xargs)" "$M-safecc $M-safec++ $G-safecc $G-safec++ safecc safec++"
assert_eq "$(safe_c_addon_paths | xargs)" \
  "elide-toolchain/libexec/safe-c elide-toolchain/share/safe-c elide-toolchain/bin/$M-safecc elide-toolchain/bin/$M-safec++ elide-toolchain/bin/$G-safecc elide-toolchain/bin/$G-safec++ elide-toolchain/bin/safecc elide-toolchain/bin/safec++"
assert_contains "$(safe_c_addon_excludes | xargs)" "--exclude=elide-toolchain/libexec/safe-c"
assert_contains "$(safe_c_addon_excludes | xargs)" "--exclude=elide-toolchain/bin/safec++"
# the build bundle pin: the published release asset, checksummed per platform
assert_eq "$(safe_c_build_bundle_asset linux arm64)" "elide-toolchain-$SAFE_C_BUILD_BUNDLE-linux-arm64.tar.xz"
assert_eq "$(safe_c_build_bundle_url darwin arm64)" \
  "https://github.com/elide-dev/toolchain/releases/download/v$SAFE_C_BUILD_BUNDLE/elide-toolchain-$SAFE_C_BUILD_BUNDLE-darwin-arm64.tar.xz"
for p in "linux amd64" "linux arm64" "darwin arm64"; do
  # shellcheck disable=SC2086
  assert_ok grep -Eq '^[0-9a-f]{64}$' <<< "$(safe_c_build_bundle_sha256 $p)"
done
assert_eq "$(safe_c_build_bundle_sha256 darwin amd64)" ""
# the submodule is only required when the add-on is built
assert_ok env BUILD_SAFE_C=no bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/safe-c.sh'; submodule_optional safe-c"
assert_fails env BUILD_SAFE_C=yes bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/safe-c.sh'; submodule_optional safe-c"
assert_fails env BUILD_SAFE_C=no bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/safe-c.sh'; submodule_optional llvm"
# metadata: one key per line (the POSIX sh readers use sed), version = the bundle it pairs with
j="$(safe_c_addon_json required)"
assert_eq "$(python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["addon"], d["version"], d["defaultTriple"], " ".join(d["triples"]), d["cfMarkers"], d["revision"])' <<< "$j")" \
  "safe-c 2026.12.9 $G $M $G required $SAFE_C_REV"
assert_contains "$j" "\"asset\": \"$(safe_c_asset_name)\""

# --- front-end ----------------------------------------------------------------------------------
# A fake bundle (linux-amd64 shape) with a fake add-on clang that prints its name and argv.
B="$T/with space/elide-toolchain"
mkdir -p "$B/bin" "$B/share/elide-toolchain" "$B/libexec/safe-c/bin" "$B/share/safe-c"
for t in $G $M; do : > "$B/bin/$t.cfg"; done
echo 2026.12.9 > "$B/share/elide-toolchain/VERSION"
cat > "$B/libexec/safe-c/bin/clang" <<'EOF'
#!/bin/sh
echo "prog=${0##*/}"
for a in "$@"; do echo "arg=$a"; done
EOF
chmod +x "$B/libexec/safe-c/bin/clang"
ln -s clang "$B/libexec/safe-c/bin/clang++"
safe_c_addon_json unavailable > "$B/share/safe-c/safe-c.addon.json"
install_safe_c_frontends "$B"
for f in $(safe_c_frontends); do assert_ok test -x "$B/bin/$f"; assert_fails test -L "$B/bin/$f"; done
root="$(cd "$B" && pwd -P)"
args() { "$@" 2>&1 | sed -n 's/^arg=//p'; }
prog() { "$@" 2>&1 | sed -n 's/^prog=//p'; }

c="$(args "$B/bin/$M-safecc" -fsyntax-only "a b.c")"
assert_eq "$(prog "$B/bin/$M-safecc" x.c)" clang "C front-end runs the add-on's clang"
assert_eq "$c" "--config=$root/bin/$M.cfg
-fsafe-c
-iquote
$root/share/safe-c/safe-c-std
-I
$root/share/safe-c/safe-c-types
-fsyntax-only
a b.c" "C front-end argv (the user's arguments last, spaces kept)"
cxx="$(args "$B/bin/$G-safec++" -fsyntax-only x.cpp)"
assert_eq "$(prog "$B/bin/$G-safec++" x.cpp)" "clang++" "C++ front-end runs clang++"
assert_eq "$cxx" "--config=$root/bin/$G.cfg
-fsafe-cxx
-std=c++20
-isystem
$root/share/safe-c/safe-cxx-std
-fsyntax-only
x.cpp" "C++ front-end argv"
# Unprefixed names use the add-on's default triple (the gnu one on Linux).
assert_contains "$(args "$B/bin/safecc" x.c)" "--config=$root/bin/$G.cfg"
assert_contains "$(args "$B/bin/safec++" x.cpp)" "-fsafe-cxx"
# Compiling (-c/-o) passes through unchanged; it works but is unsupported (docs/safe-c.md).
assert_eq "$(args "$B/bin/$G-safecc" -c x.c -o "out dir/x.o" | tail -n 4)" $'-c\nx.c\n-o\nout dir/x.o'
# Reached through a symlink elsewhere: the link's own name picks the language and triple, the
# target picks the bundle.
mkdir -p "$T/links"
ln -s "$B/bin/$G-safec++" "$T/links/safec++"
ln -s "$B/bin/$M-safecc" "$T/links/cc-for-ci"
assert_contains "$(args "$T/links/safec++" x.cpp)" "-fsafe-cxx"
assert_contains "$(args "$T/links/cc-for-ci" x.c)" "--config=$root/bin/$M.cfg"

# Relocation: move the bundle under another path with a space.
mv "$T/with space" "$T/moved here"
B="$T/moved here/elide-toolchain"; moved="$(cd "$B" && pwd -P)"
assert_contains "$(args "$B/bin/$G-safecc" x.c)" "--config=$moved/bin/$G.cfg" "relocated cfg"
assert_contains "$(args "$B/bin/$G-safecc" x.c)" "$moved/share/safe-c/safe-c-std" "relocated headers"
assert_not_contains "$(args "$B/bin/$G-safecc" x.c)" "with space" "nothing of the old location"

# Refusals: exit 2 with a clear message.
refusal() { "$@" >/dev/null 2>"$T/err"; echo "$?"; }
cp "$B/bin/safecc" "$B/bin/riscv64-unknown-linux-gnu-safecc"
assert_eq "$(refusal "$B/bin/riscv64-unknown-linux-gnu-safecc" x.c)" 2 "unknown triple"
assert_contains "$(cat "$T/err")" "riscv64-unknown-linux-gnu"
cp "$B/bin/safecc" "$T/oddname"
assert_eq "$(refusal "$T/oddname" x.c)" 2 "unrecognized invocation name"
sed -i.bak 's/"version": "2026.12.9"/"version": "2026.12.8"/' "$B/share/safe-c/safe-c.addon.json"
assert_eq "$(refusal "$B/bin/$G-safecc" x.c)" 2 "version skew"
assert_contains "$(cat "$T/err")" "2026.12.8"
assert_contains "$(cat "$T/err")" "2026.12.9"
mv "$B/share/safe-c/safe-c.addon.json.bak" "$B/share/safe-c/safe-c.addon.json"
assert_eq "$(refusal "$B/bin/$G-safecc" x.c)" 0 "restored add-on"
mv "$B/libexec/safe-c" "$T/libexec-away"
assert_eq "$(refusal "$B/bin/$G-safecc" x.c)" 2 "add-on not installed"
assert_contains "$(cat "$T/err")" "safe-c add-on not installed"
assert_eq "$(refusal "$B/bin/safec++" x.cpp)" 2 "add-on not installed (C++)"
assert_contains "$(cat "$T/err")" "safe-c add-on not installed"

# --- stage 65 helpers -----------------------------------------------------------------------------
# shellcheck source=scripts/stages/65-safe-c.sh
source "$ROOT_DIR/scripts/stages/65-safe-c.sh"
assert_fails env BUILD_SAFE_C=no bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/safe-c.sh'; source '$ROOT_DIR/scripts/stages/65-safe-c.sh'; stage_applies"
assert_ok env BUILD_SAFE_C=yes bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/safe-c.sh'; source '$ROOT_DIR/scripts/stages/65-safe-c.sh'; stage_applies"
cm="$(safe_c_cmake_args linux "$T/bb" "$T/inst" | xargs)"
for want in "-DLLVM_ENABLE_PROJECTS=clang;mlir" -DCLANG_ENABLE_CIR=ON "-DLLVM_TARGETS_TO_BUILD=X86;AArch64" \
    "-DCMAKE_C_COMPILER=$T/bb/bin/$G-clang" "-DCMAKE_CXX_COMPILER=$T/bb/bin/$G-clang++" \
    -DLLVM_STATIC_LINK_CXX_STDLIB=ON -DLLVM_ENABLE_LIBCXX=ON "-DLLVM_DEFAULT_TARGET_TRIPLE=$G" \
    -fcf-protection=full -DCMAKE_INSTALL_PREFIX="$T/inst" -DLLVM_INCLUDE_TESTS=OFF; do
  assert_contains "$cm" "$want" "stage 65 cmake: $want"
done
assert_not_contains "$cm" "-DLLVM_ENABLE_ASSERTIONS=ON"
cmd="$(ELIDE_HOST_ARCH=arm64 ALL_TARGETS="aarch64-unknown-linux-musl aarch64-unknown-linux-gnu" safe_c_cmake_args linux "$T/bb" "$T/inst" | xargs)"
assert_contains "$cmd" "-mbranch-protection=standard"
mkdir -p "$T/xc"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "/xcode/$2"\n' > "$T/xc/xcrun"; chmod +x "$T/xc/xcrun"
cmd="$(ALL_TARGETS=arm64-apple-darwin SDKROOT=/sdk PATH="$T/xc:$PATH" safe_c_cmake_args darwin "" "$T/inst" | xargs)"
assert_contains "$cmd" "-DCMAKE_CXX_COMPILER=/xcode/clang++"
assert_contains "$cmd" "-DCMAKE_OSX_ARCHITECTURES=arm64"
assert_contains "$cmd" "-DCMAKE_OSX_DEPLOYMENT_TARGET=$MACOS_MIN"
assert_contains "$cmd" "-DLLVM_DEFAULT_TARGET_TRIPLE=arm64-apple-darwin"
assert_not_contains "$cmd" "-DLLVM_STATIC_LINK_CXX_STDLIB"
# With a compiler launcher, LLVM's PCH is off (ccache must not relax PCH validation).
mkdir -p "$T/fakebin"; printf '#!/bin/sh\n' > "$T/fakebin/ccache"; chmod +x "$T/fakebin/ccache"
assert_contains "$(USE_CCACHE=yes PATH="$T/fakebin:$PATH" safe_c_cmake_args linux "$T/bb" "$T/inst" | xargs)" \
  "-DCMAKE_DISABLE_PRECOMPILE_HEADERS=ON"
assert_contains "$(USE_CCACHE=yes PATH="$T/fakebin:$PATH" safe_c_cmake_args linux "$T/bb" "$T/inst" | xargs)" \
  "-DCMAKE_CXX_COMPILER_LAUNCHER=ccache"

# install_safe_c_tree: the cmake install prefix and the fork's header sets into the bundle layout.
# The resource directory follows the fork's LLVM major (99 here), not the main build's LLVM_MAJOR.
I="$T/inst"; S="$T/src"; D="$T/out/elide-toolchain"; FM=99
mkdir -p "$I/bin" "$I/lib/clang/$FM/include" "$S/safe-c-std/tests" "$S/safe-c-std/misuse" \
  "$S/safe-c-types/openssl" "$S/safe-c-types/tests" "$S/safe-cxx-std/safe" "$D/bin" "$S/cmake/Modules"
assert_fails bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/safe-c.sh'; safe_c_llvm_major '$S'" 2>/dev/null
printf 'if(NOT DEFINED LLVM_VERSION_MAJOR)\n  set(LLVM_VERSION_MAJOR %s)\nendif()\nif(NOT DEFINED LLVM_VERSION_MINOR)\n  set(LLVM_VERSION_MINOR 1)\nendif()\n' "$FM" \
  > "$S/cmake/Modules/LLVMVersion.cmake"
assert_eq "$(safe_c_llvm_major "$S")" "$FM" "fork LLVM major from LLVMVersion.cmake"
printf '#!/bin/sh\n' > "$I/bin/clang"; chmod +x "$I/bin/clang"; ln -s clang "$I/bin/clang++"; ln -s clang "$I/bin/clang-23"
: > "$I/lib/clang/$FM/include/safec.h"; : > "$I/lib/clang/$FM/include/safec-libc.apinotes"
: > "$S/safe-c-std/text.h"; : > "$S/safe-c-std/tests/t.c"; : > "$S/safe-c-std/misuse/a1.c"
: > "$S/safe-c-types/openssl/ssl.h"; : > "$S/safe-c-types/tests/zlib.c"; : > "$S/safe-c-types/README.md"
: > "$S/safe-cxx-std/safe/fd.hpp"; : > "$S/safe-cxx-std/README.md"; : > "$S/LICENSE.TXT"
install_safe_c_tree "$I" "$S" "$D"
assert_ok test -x "$D/libexec/safe-c/bin/clang"
assert_ok test -L "$D/libexec/safe-c/bin/clang++"
assert_eq "$(readlink "$D/libexec/safe-c/bin/clang++")" clang
assert_file "$D/libexec/safe-c/lib/clang/$FM/include/safec.h"
assert_file "$D/libexec/safe-c/lib/clang/$FM/include/safec-libc.apinotes"
assert_eq "$(readlink "$D/libexec/safe-c/include")" "../../include" "libc++ headers come from the main bundle"
assert_file "$D/share/safe-c/safe-c-std/text.h"
assert_file "$D/share/safe-c/safe-c-types/openssl/ssl.h"
assert_file "$D/share/safe-c/safe-cxx-std/safe/fd.hpp"
assert_file "$D/share/safe-c/licenses/LICENSE.TXT"
assert_fails test -e "$D/share/safe-c/safe-c-std/tests"
assert_fails test -e "$D/share/safe-c/safe-c-std/misuse"
assert_fails test -e "$D/share/safe-c/safe-c-types/tests"
assert_eq "$(find "$D/libexec" -type l -lname '/*' | head -1)" "" "relative symlinks only"

# safe_c_cf_markers: a probe that fails to compile or link dies; one that links without the note
# yields "unavailable" only for a build bundle listed in SAFE_C_CF_UNMARKED_BUNDLES.
CB="$T/cfbb"; mkdir -p "$CB/bin"
cf_fake() { # LINK (ok|fail) NOTE (yes|no)
  # shellcheck disable=SC2016
  printf '#!/bin/sh\n[ %s = ok ] || { echo "ld: error: cannot find crt1.o" >&2; exit 1; }\nwhile [ $# -gt 1 ]; do [ "$1" = -o ] && echo probe > "$2"; shift; done\n' "$1" > "$CB/bin/$G-clang++"
  if [ "$2" = yes ]; then printf '#!/bin/sh\necho "  Properties: x86 feature: IBT, SHSTK"\n' > "$CB/bin/llvm-readelf"
  else printf '#!/bin/sh\necho "  Build ID: 00"\n' > "$CB/bin/llvm-readelf"; fi
  chmod +x "$CB/bin/$G-clang++" "$CB/bin/llvm-readelf"
}
cfm() { (safe_c_cf_markers "$CB" "$G" "$T/probe-$RANDOM") 2>"$T/cferr"; }
cf_fake ok yes; assert_eq "$(cfm)" required "marked probe: required"
cf_fake ok no; assert_eq "$(SAFE_C_BUILD_BUNDLE=2026.12.2 SAFE_C_CF_UNMARKED_BUNDLES="2026.12.1 2026.12.2" cfm)" unavailable "listed unmarked bundle"
cf_fake ok no; out="$(SAFE_C_BUILD_BUNDLE=2026.12.5 SAFE_C_CF_UNMARKED_BUNDLES=2026.12.2 cfm)"; rc=$?
assert_eq "$rc" 1 "unlisted bundle without the note dies"; assert_eq "$out" "" "no cfMarkers printed"
assert_contains "$(cat "$T/cferr")" "not in SAFE_C_CF_UNMARKED_BUNDLES"
cf_fake fail no; out="$(SAFE_C_BUILD_BUNDLE=2026.12.2 SAFE_C_CF_UNMARKED_BUNDLES=2026.12.2 cfm)"; rc=$?
assert_eq "$rc" 1 "probe link failure dies even for a listed bundle"; assert_eq "$out" "" "link failure is not unavailable"
assert_contains "$(cat "$T/cferr")" "cannot compile and link the control-flow probe"
assert_eq "$(ALL_TARGETS=arm64-apple-darwin; safe_c_cf_markers "$CB" arm64-apple-darwin "$T/probe-d")" none
assert_contains "$(sed -n '/^SAFE_C_CF_UNMARKED_BUNDLES=/p' "$ROOT_DIR/versions.env")" "$SAFE_C_BUILD_BUNDLE"
assert_ok safe_c_cf_unmarked_allowed 2026.12.2
assert_fails safe_c_cf_unmarked_allowed 2026.12.20
assert_fails safe_c_cf_unmarked_allowed ""

# package_safe_c_addon: only the add-on's paths, with a checksum, never the main bundle's files.
: > "$D/bin/clang"; mkdir -p "$D/share/elide-toolchain"; echo 2026.12.9 > "$D/share/elide-toolchain/VERSION"
install_safe_c_frontends "$D"
safe_c_addon_json unavailable > "$D/share/safe-c/safe-c.addon.json"
BUNDLE_DIR="$D" DIST_DIR="$T/dist" XZ_LEVEL=0 package_safe_c_addon 2>/dev/null
a="$T/dist/$(safe_c_asset_name)"
assert_file "$a"
assert_eq "$(cut -d' ' -f1 "$a.sha256")" "$(sha256_of "$a")"
listing="$(tar -tJf "$a")"
assert_contains "$listing" "elide-toolchain/libexec/safe-c/bin/clang"
assert_contains "$listing" "elide-toolchain/share/safe-c/safe-c.addon.json"
assert_contains "$listing" "elide-toolchain/bin/$G-safec++"
assert_not_contains "$listing" "elide-toolchain/bin/clang"$'\n'
assert_not_contains "$listing" "share/elide-toolchain/VERSION"
assert_fails env ELIDE_OUT_DIR="$T/nowhere" ELIDE_DIST_DIR="$T/dist2" bash -c \
  "source '$ROOT_DIR/scripts/lib/env.sh'; source '$ROOT_DIR/scripts/stages/65-safe-c.sh'; package_safe_c_addon"

# scripts/verify/safe-c.sh judges the fixtures: a fake add-on clang that reports each canary's
# expected diagnostic passes; one that trips a ClangIR NYI path, or accepts a canary, fails.
V="$T/verify"; VB="$V/out/elide-toolchain"
mkdir -p "$VB/bin" "$VB/share/elide-toolchain" "$VB/libexec/safe-c/bin" "$VB/share/safe-c/licenses"
for t in $G $M; do : > "$VB/bin/$t.cfg"; done
echo 2026.12.9 > "$VB/share/elide-toolchain/VERSION"
fake_clang() { # MODE: good | nyi | accept | split; [BUILD_BUNDLE recorded in the add-on's metadata]
  local rec="${2:-$SAFE_C_BUILD_BUNDLE}"
  cat > "$VB/libexec/safe-c/bin/clang" <<EOF
#!/bin/sh
mode=$1 o="" src=""
while [ \$# -gt 0 ]; do
  case \$1 in --version) echo "Elide Safe C clang version 23.1.6"; exit 0 ;; -o) o=\$2; shift ;; *.c|*.cpp) src=\$1 ;; esac
  shift
done
want=\$(sed -n 's#^// expect-error: ##p' "\$src")
if [ -n "\$want" ] && [ "\$mode" != accept ]; then
  case "\$mode:\$src" in nyi:*uaf.c) echo "error: ClangIR code gen Not Yet Implemented: x" >&2; exit 1 ;; esac
  [ "\$mode" = split ] && { echo "\$src:7:3: error: something else" >&2; echo "note: \$want" >&2; exit 1; }
  echo "\$src:7:3: error: \$want" >&2; exit 1
fi
[ -z "\$o" ] || echo obj > "\$o"
EOF
  chmod +x "$VB/libexec/safe-c/bin/clang"
  ln -sfn clang "$VB/libexec/safe-c/bin/clang++"
  (cd "$V/out" && tar -cJf "$V/bundle.tar.xz" elide-toolchain/bin/*.cfg elide-toolchain/share/elide-toolchain)
  # shellcheck disable=SC2016
  (ELIDE_OUT_DIR="$V/out" ELIDE_DIST_DIR="$V/dist" XZ_LEVEL=0 bash -c '
    source "$ROOT_DIR/scripts/lib/env.sh"; source "$ROOT_DIR/scripts/stages/65-safe-c.sh"
    install_safe_c_frontends "$BUNDLE_DIR"
    SAFE_C_BUILD_BUNDLE="$1" safe_c_addon_json unavailable > "$BUNDLE_DIR/share/safe-c/safe-c.addon.json"
    package_safe_c_addon' _ "$rec" 2>/dev/null)
}
vrun() { ELIDE_CACHE_DIR="$V/cache" bash "$ROOT_DIR/scripts/verify/safe-c.sh" "$V/bundle.tar.xz" "$V/dist/$(safe_c_asset_name)" 2>&1; }
fake_clang good; out="$(vrun)"; rc=$?
assert_eq "$rc" 0 "verify passes a well-behaved add-on: $(grep FAIL <<< "$out" | head -3)"
assert_contains "$out" "ok    safe-c canary uaf.c $G (relocated)"
assert_contains "$out" "ok    safe-c refuses without the add-on"
assert_contains "$out" "skip  safe-c control-flow note"
fake_clang nyi; out="$(vrun)"; rc=$?
assert_eq "$rc" 1 "a ClangIR NYI is a failure"
assert_contains "$out" "FAIL  safe-c canary uaf.c $G: ClangIR not-yet-implemented path"
fake_clang split; out="$(vrun)"; rc=$?
assert_eq "$rc" 1 "the expected text must be on an error: line"
assert_contains "$out" "FAIL  safe-c canary oob.c $G: no '"
# cfMarkers unavailable is accepted only for a build bundle in SAFE_C_CF_UNMARKED_BUNDLES.
fake_clang good 2026.12.5; out="$(vrun)"; rc=$?
assert_eq "$rc" 1 "unavailable for an unlisted build bundle fails"
assert_contains "$out" "FAIL  safe-c control-flow note"
assert_contains "$out" "2026.12.5 not in SAFE_C_CF_UNMARKED_BUNDLES"
fake_clang accept; out="$(vrun)"; rc=$?
assert_eq "$rc" 1 "an accepted canary is a failure"
assert_contains "$out" "FAIL  safe-c canary oob.c $M: accepted"
echo 0000 > "$V/dist/$(safe_c_asset_name).sha256"
assert_fails vrun

# Stage 90 keeps every add-on path out of the main archive.
assert_contains "$(sed -n '/^stage_main()/,/^}/p' "$ROOT_DIR/scripts/stages/90-package.sh")" "safe_c_addon_excludes"
# Stage 00 tolerates an uninitialised safe-c unless BUILD_SAFE_C=yes.
assert_contains "$(sed -n '/^check_submodules()/,/^}/p' "$ROOT_DIR/scripts/stages/00-sources.sh")" "submodule_optional"
# .gitmodules: never fetched by a plain `git submodule update --init`.
assert_eq "$(git -C "$ROOT_DIR" config -f .gitmodules submodule.safe-c.update)" none
assert_eq "$(git -C "$ROOT_DIR" config -f .gitmodules submodule.safe-c.shallow)" true
assert_eq "$(git -C "$ROOT_DIR" ls-files -s -- safe-c | awk '{print $1, $2}')" "160000 $SAFE_C_REV"
finish
