#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"

T="$(mktemp -d)"
B="$T/with space/toolchain-renamed"
mkdir -p "$B/bin" "$B/share/elide-toolchain/cmake"
cp "$ROOT_DIR/src/elide-toolchain" "$B/bin/elide-toolchain"
chmod +x "$B/bin/elide-toolchain"
touch "$B/bin/x86_64-unknown-linux-gnu.cfg" "$B/bin/x86_64-unknown-linux-musl.cfg"
echo 2026.10.0 > "$B/share/elide-toolchain/VERSION"
H="$B/bin/elide-toolchain"
root="$(cd "$B" && pwd -P)"

assert_eq "$("$H" home)" "$root"
assert_eq "$("$H" version)" "2026.10.0"
assert_eq "$("$H" targets | xargs)" "x86_64-unknown-linux-gnu x86_64-unknown-linux-musl"

mkdir -p "$T/elsewhere"; ln -s "$H" "$T/elsewhere/et"
assert_eq "$("$T/elsewhere/et" home)" "$root" "resolves through symlinks"

sh_out="$("$H" env)"
assert_contains "$sh_out" "export ELIDE_TOOLCHAIN_HOME='$root'"
assert_contains "$sh_out" "export PATH='$root/bin':\"\$PATH\""
assert_not_contains "$sh_out" "CC="

gnu="$("$H" env --target x86_64-unknown-linux-gnu)"
assert_contains "$gnu" "export CC='$root/bin/x86_64-unknown-linux-gnu-clang'"
assert_contains "$gnu" "export CXX='$root/bin/x86_64-unknown-linux-gnu-clang++'"
assert_contains "$gnu" "export PKG_CONFIG_SYSROOT_DIR='$root/sysroot/x86_64-unknown-linux-gnu'"
assert_contains "$gnu" "export CMAKE_TOOLCHAIN_FILE='$root/share/elide-toolchain/cmake/x86_64-unknown-linux-gnu.cmake'"
assert_contains "$gnu" "export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="
# the sh output must be eval-able even with spaces in the path
assert_eq "$(eval "$gnu"; printf '%s' "$CC")" "$root/bin/x86_64-unknown-linux-gnu-clang"

assert_contains "$("$H" env --target x86_64-unknown-linux-musl --static)" "export LDFLAGS='-static'"
assert_fails "$H" env --target x86_64-unknown-linux-gnu --static
assert_contains "$("$H" env --target x86_64-unknown-linux-gnu --static 2>&1 || true)" "only supported for musl"
assert_fails "$H" env --static
assert_fails "$H" env --target aarch64-unknown-linux-gnu
assert_fails "$H" env --format yaml
assert_fails "$H" frobnicate

json="$("$H" env --target x86_64-unknown-linux-musl --format json)"
assert_eq "$(printf '%s' "$json" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["CC"].endswith("x86_64-unknown-linux-musl-clang"), "PATH" in d)')" "True False"
gh="$("$H" env --target x86_64-unknown-linux-musl --format github)"
assert_contains "$gh" "CC=$root/bin/x86_64-unknown-linux-musl-clang"
assert_not_contains "$gh" "export "

# flags: Propeller, DeduBB and MemProf consumer flags.
touch "$B/bin/arm64-apple-darwin.cfg"
f="$("$H" flags --target x86_64-unknown-linux-gnu memprof-use=/p/app.memprofdata)"
assert_contains "$f" "-fmemory-profile-use=/p/app.memprofdata"
assert_contains "$f" "-Wl,-mllvm,-supports-hot-cold-new"
assert_contains "$f" "-Wl,-u,_Znwm12__hot_cold_t -lelidealloc-shim -lmimalloc"
assert_contains "$f" "export ELIDE_RUSTFLAGS='-Clinker-plugin-lto"
assert_contains "$f" "-Clink-arg=-Wl,-mllvm,-supports-hot-cold-new"
assert_not_contains "$f" "export PATH="
assert_eq "$(eval "$f"; printf '%s' "$ELIDE_CFLAGS")" "-flto=thin -gmlt -fdebug-info-for-profiling -fmemory-profile-use=/p/app.memprofdata"
assert_contains "$("$H" flags --target x86_64-unknown-linux-musl memprof-use=/p/a)" "-lelidealloc-shim -static"
# Linux archives are fat: LTO links must ask lld for their bitcode; darwin's are pure bitcode.
assert_contains "$(eval "$f"; printf '%s' "$ELIDE_LDFLAGS")" "-ffat-lto-objects"
# rustc does not put clang in LTO mode, so Rust gets the lld flag itself.
assert_contains "$(eval "$f"; printf '%s' "$ELIDE_RUSTFLAGS")" "-Clink-arg=-Wl,--fat-lto-objects"
assert_not_contains "$(eval "$f"; printf '%s' "$ELIDE_RUSTFLAGS")" "-Clink-arg=-ffat-lto-objects"
assert_contains "$("$H" flags --target x86_64-unknown-linux-musl propeller-baseline)" "-ffat-lto-objects"
assert_not_contains "$("$H" flags --target arm64-apple-darwin memprof-use=/p/a)" "-ffat-lto-objects"
assert_not_contains "$("$H" flags --target x86_64-unknown-linux-gnu memprof-instrument)" "-ffat-lto-objects"
assert_contains "$("$H" flags --target x86_64-unknown-linux-gnu memprof-instrument)" "-fmemory-profile -gmlt"
# lto: plain ThinLTO link flags for build-system integrations (issue #13).
l="$("$H" flags --target x86_64-unknown-linux-gnu lto)"
assert_eq "$(eval "$l"; printf '%s' "$ELIDE_CFLAGS")" "-flto=thin"
assert_eq "$(eval "$l"; printf '%s' "$ELIDE_LDFLAGS")" "-flto=thin -fuse-ld=lld -ffat-lto-objects"
assert_eq "$(eval "$l"; printf '%s' "$ELIDE_RUSTFLAGS")" "-Clinker-plugin-lto -Clinker=$root/bin/x86_64-unknown-linux-gnu-clang -Clink-arg=-fuse-ld=lld -Clink-arg=-Wl,--fat-lto-objects"
assert_eq "$("$H" flags --target x86_64-unknown-linux-gnu lto --format json | python3 -c 'import json,sys; print(json.load(sys.stdin)["ELIDE_LDFLAGS"])')" "-flto=thin -fuse-ld=lld -ffat-lto-objects"
assert_eq "$(eval "$("$H" flags --target arm64-apple-darwin lto)"; printf '%s' "$ELIDE_LDFLAGS")" "-flto=thin -fuse-ld=lld"
assert_not_contains "$("$H" flags --target arm64-apple-darwin lto)" "fat-lto-objects"
assert_fails "$H" flags --target x86_64-unknown-linux-musl memprof-instrument
assert_contains "$("$H" flags --target x86_64-unknown-linux-musl memprof-instrument 2>&1 || true)" "x86_64-unknown-linux-gnu only"
b="$("$H" flags --target x86_64-unknown-linux-gnu propeller-baseline)"
assert_contains "$b" "-fbasic-block-address-map"
assert_contains "$b" "-Wl,--lto-basic-block-address-map"
u="$("$H" flags --target x86_64-unknown-linux-gnu propeller-use=/c/cc.txt,/c/ld.txt dedubb-apply=/d/x.txt)"
assert_contains "$u" "-Wl,--lto-basic-block-sections=/c/cc.txt"
assert_contains "$u" "-Wl,--symbol-ordering-file=/c/ld.txt"
assert_contains "$u" "-Wl,-mllvm,-dedubb-directives=/d/x.txt"
assert_not_contains "$u" "-fbasic-block-address-map"
d="$("$H" flags --target x86_64-unknown-linux-musl dedubb-apply=/d/x.txt)"
assert_contains "$d" "-Wl,--lto-basic-block-address-map"
assert_contains "$d" "-Wl,-mllvm,-dedubb-directives=/d/x.txt"
assert_fails "$H" flags --target arm64-apple-darwin propeller-baseline
assert_fails "$H" flags --target arm64-apple-darwin dedubb-apply=/d/x.txt
assert_contains "$("$H" flags --target arm64-apple-darwin memprof-use=/p/a)" "-Wl,-u,__Znwm12__hot_cold_t -lelidealloc-shim"
assert_fails "$H" flags --target x86_64-unknown-linux-gnu propeller-use=/only-one
assert_fails "$H" flags --target x86_64-unknown-linux-gnu frobnicate
assert_fails "$H" flags memprof-use=/p/a
fj="$("$H" flags --target x86_64-unknown-linux-gnu propeller-baseline --format json)"
assert_eq "$(printf '%s' "$fj" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(sorted(d))')" "['ELIDE_CFLAGS', 'ELIDE_CXXFLAGS', 'ELIDE_LDFLAGS', 'ELIDE_RUSTFLAGS']"

# --- sanitizers (spec 2026-10-05 §5.2) ---------------------------------------------------------
G=x86_64-unknown-linux-gnu M=x86_64-unknown-linux-musl
SD="$B/share/elide-toolchain/sanitizers"
mkdir -p "$SD" "$B/lib/clang/23/lib/$G"
for c in $G-asan $G-tsan $G-msan $G-ubsan $G-safestack $M-ubsan; do : > "$SD/$c.cfg"; done
: > "$B/lib/clang/23/lib/$G/libclang_rt.asan.so"
out="$("$H" env --target $G --sanitizer asan --format json 2>"$T/warn")"
q() { printf '%s' "$out" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('$1',''))"; }
assert_eq "$(q CC)" "$root/bin/$G-asan-clang"
assert_eq "$(q CXX)" "$root/bin/$G-asan-clang++"
assert_eq "$(q CMAKE_TOOLCHAIN_FILE)" "$root/share/elide-toolchain/cmake/$G-asan.cmake"
assert_eq "$(q CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER)" "$root/bin/$G-asan-clang"
assert_eq "$(q CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS)" "-Zsanitizer=address -Zexternal-clangrt"
assert_eq "$(q ELIDE_SANITIZER)" "asan"
assert_eq "$(q ELIDE_SANITIZER_RUNTIME)" "$root/lib/clang/23/lib/$G/libclang_rt.asan.so"
assert_eq "$(q PKG_CONFIG_SYSROOT_DIR)" "$root/sysroot/$G"
assert_contains "$(cat "$T/warn")" "not instrumented"
assert_eq "$(printf '%s' "$out" | grep -o '"CC"' | wc -l | xargs)" "1" "CC emitted once"
assert_fails "$H" env --target $G --sanitizer msan
assert_contains "$("$H" env --target $G --sanitizer msan 2>&1 || true)" "sanitizer-msan"
A=aarch64-unknown-linux-gnu   # add-ons are x86_64-only: no add-on path for aarch64 msan
touch "$B/bin/$A.cfg"; : > "$SD/$A-msan.cfg"; mkdir -p "$B/lib/clang/23/lib/$A"
assert_contains "$("$H" env --target $A --sanitizer msan 2>&1 || true)" "published only for x86_64-unknown-linux-gnu"
rm -f "$B/bin/$A.cfg" "$SD/$A-msan.cfg"
assert_fails "$H" env --target $M --sanitizer asan
assert_contains "$("$H" env --target $M --sanitizer asan 2>&1 || true)" "static-only"
assert_fails "$H" env --target $G --sanitizer asan --static
assert_fails "$H" env --target $G --sanitizer bogus
assert_fails "$H" env --sanitizer asan
assert_ok "$H" env --target $M --sanitizer ubsan --static
# safestack: no add-on, no Rust flags, no shared runtime to preload
out="$("$H" env --target $G --sanitizer safestack --format json 2>"$T/warn")"
assert_eq "$(q CC)" "$root/bin/$G-safestack-clang"
assert_eq "$(q ELIDE_SANITIZER)" "safestack"
assert_eq "$(q ELIDE_SANITIZER_RUNTIME)" ""
assert_eq "$(q PKG_CONFIG_SYSROOT_DIR)" "$root/sysroot/$G"
assert_not_contains "$out" "RUSTFLAGS"
assert_eq "$(cat "$T/warn")" "" "safestack needs no add-on warning"
assert_contains "$("$H" sanitizers --target $G)" "safestack n/a"
out="$("$H" env --target $G --sanitizer ubsan --format json)"
assert_not_contains "$out" "RUSTFLAGS"
# add-on installed: farm sysroot for pkg-config; version must match the bundle
mkdir -p "$B/sysroot/$G+msan/usr/lib"
: > "$SD/$G-msan.addon.cfg"
printf '{"sanitizer": "msan", "version": "2026.10.0"}\n' > "$SD/msan.addon.json"
out="$("$H" env --target $G --sanitizer msan --format json)"
assert_eq "$(q PKG_CONFIG_SYSROOT_DIR)" "$root/sysroot/$G+msan"
assert_eq "$(q CC)" "$root/bin/$G-msan-clang"
printf '{"sanitizer": "msan", "version": "1999.1.0"}\n' > "$SD/msan.addon.json"
assert_fails "$H" env --target $G --sanitizer msan
assert_contains "$("$H" env --target $G --sanitizer msan 2>&1 || true)" "1999.1.0"
printf '{"sanitizer": "msan", "version": "2026.10.0"}\n' > "$SD/msan.addon.json"
lst="$("$H" sanitizers --target $G)"
assert_contains "$lst" "msan"
assert_contains "$lst" "installed (required)"
assert_contains "$lst" "absent (recommended)"
assert_not_contains "$("$H" sanitizers --target $M)" "asan"

# addon install from a local archive (+ .sha256), into the bundle root
A="$T/addon"; mkdir -p "$A/elide-toolchain/share/elide-toolchain/sanitizers" "$A/elide-toolchain/sysroot/$G+tsan/usr/lib"
printf '{"sanitizer": "tsan", "version": "2026.10.0"}\n' > "$A/elide-toolchain/share/elide-toolchain/sanitizers/tsan.addon.json"
: > "$A/elide-toolchain/share/elide-toolchain/sanitizers/$G-tsan.addon.cfg"
tar -C "$A" -cJf "$T/tsan.tar.xz" elide-toolchain
assert_fails "$H" addon install sanitizer-tsan --from "$T/tsan.tar.xz"     # no .sha256
(cd "$T" && sha256sum tsan.tar.xz > tsan.tar.xz.sha256)
assert_ok "$H" addon install sanitizer-tsan --from "$T/tsan.tar.xz"
assert_file "$SD/$G-tsan.addon.cfg"
assert_fails test -e "$B/../elide-toolchain"
assert_eq "$(q2() { "$H" env --target $G --sanitizer tsan --format json | python3 -c 'import json,sys; print(json.load(sys.stdin)["PKG_CONFIG_SYSROOT_DIR"])'; }; q2)" "$root/sysroot/$G+tsan"
printf '{"sanitizer": "tsan", "version": "1999.1.0"}\n' > "$A/elide-toolchain/share/elide-toolchain/sanitizers/tsan.addon.json"
tar -C "$A" -cJf "$T/old.tar.xz" elide-toolchain
assert_fails "$H" addon install sanitizer-tsan --from "$T/old.tar.xz" --no-verify
assert_fails "$H" addon install sanitizer-bogus --from "$T/old.tar.xz"

# a mismatched add-on is refused before anything is extracted
mkdir -p "$T/a2/elide-toolchain/share/elide-toolchain/sanitizers"
printf '{"sanitizer": "asan", "version": "1999.1.0"}\n' > "$T/a2/elide-toolchain/share/elide-toolchain/sanitizers/asan.addon.json"
: > "$T/a2/elide-toolchain/share/elide-toolchain/sanitizers/$G-asan.addon.cfg"
tar -C "$T/a2" -cJf "$T/asan-old.tar.xz" elide-toolchain
assert_fails "$H" addon install sanitizer-asan --from "$T/asan-old.tar.xz" --no-verify
assert_fails test -e "$SD/$G-asan.addon.cfg"
# an archive that is not the named add-on is refused
assert_fails "$H" addon install sanitizer-asan --from "$T/tsan.tar.xz" --no-verify
assert_fails test -e "$SD/asan.addon.json"
# download path (curl/wget on a file:// URL): checksum verified, then extracted
if command -v curl >/dev/null 2>&1; then
  printf '{"sanitizer": "asan", "version": "2026.10.0"}\n' > "$T/a2/elide-toolchain/share/elide-toolchain/sanitizers/asan.addon.json"
  tar -C "$T/a2" -cJf "$T/asan.tar.xz" elide-toolchain
  echo "0000000000000000000000000000000000000000000000000000000000000000  asan.tar.xz" > "$T/asan.tar.xz.sha256"
  assert_fails "$H" addon install sanitizer-asan --from "file://$T/asan.tar.xz"
  assert_contains "$("$H" addon install sanitizer-asan --from "file://$T/asan.tar.xz" 2>&1 || true)" "checksum mismatch"
  assert_fails test -e "$SD/$G-asan.addon.cfg"
  (cd "$T" && sha256sum asan.tar.xz > asan.tar.xz.sha256)
  assert_ok "$H" addon install sanitizer-asan --from "file://$T/asan.tar.xz"
  assert_file "$SD/$G-asan.addon.cfg"
  assert_contains "$("$H" sanitizers --target $G)" "installed (recommended)"
  assert_contains "$("$H" addon install sanitizer-asan --from "file://$T/missing.tar.xz" 2>&1 || true)" "could not download"
fi
# option spellings and unsupported pairs
assert_eq "$("$H" env --target=$G --sanitizer=ubsan --format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["ELIDE_SANITIZER"])')" "ubsan"
assert_fails "$H" env --target $G --sanitizer hwasan
assert_contains "$("$H" env --target $G --sanitizer hwasan 2>&1 || true)" "not supported for $G"
assert_fails "$H" env --target $G --sanitizer
assert_fails "$H" addon
assert_fails "$H" addon list
assert_fails "$H" sanitizers --target aarch64-unknown-linux-gnu

# addon install safe-c (docs/safe-c.md): any bundle platform, version-checked, checksum by default
SC="$T/sc"; mkdir -p "$SC/elide-toolchain/share/safe-c" "$SC/elide-toolchain/libexec/safe-c/bin" "$SC/elide-toolchain/bin"
printf '{\n  "addon": "safe-c",\n  "version": "1999.1.0"\n}\n' > "$SC/elide-toolchain/share/safe-c/safe-c.addon.json"
printf '#!/bin/sh\n' > "$SC/elide-toolchain/libexec/safe-c/bin/clang"; chmod +x "$SC/elide-toolchain/libexec/safe-c/bin/clang"
cp "$ROOT_DIR/src/safe-c/safecc" "$SC/elide-toolchain/bin/safecc"
tar -C "$SC" -cJf "$T/safe-c-old.tar.xz" elide-toolchain
assert_contains "$("$H" addon install safe-c --from "$T/safe-c-old.tar.xz" --no-verify 2>&1 || true)" "1999.1.0"
assert_fails test -e "$B/libexec/safe-c"
printf '{\n  "addon": "safe-c",\n  "version": "2026.10.0"\n}\n' > "$SC/elide-toolchain/share/safe-c/safe-c.addon.json"
tar -C "$SC" -cJf "$T/safe-c.tar.xz" elide-toolchain
assert_fails "$H" addon install safe-c --from "$T/safe-c.tar.xz"     # no .sha256
assert_fails "$H" addon install safe-c --from "$T/tsan.tar.xz" --no-verify   # not the safe-c add-on
assert_fails test -e "$B/libexec/safe-c"
(cd "$T" && sha256sum safe-c.tar.xz > safe-c.tar.xz.sha256)
assert_contains "$("$H" addon install safe-c --from "$T/safe-c.tar.xz")" "installed safe-c add-on"
assert_ok test -x "$B/libexec/safe-c/bin/clang"
assert_ok test -x "$B/bin/safecc"
assert_contains "$("$H" addon install 2>&1 || true)" "safe-c"
rm -rf "$B/libexec/safe-c" "$B/share/safe-c" "$B/bin/safecc"

# addon install cosmo (docs/cosmo.md): any bundle platform, version-checked, checksum by default
CO="$T/co"; mkdir -p "$CO/elide-toolchain/share/cosmo" "$CO/elide-toolchain/libexec/cosmocc/bin" "$CO/elide-toolchain/bin"
printf '{\n  "addon": "cosmo",\n  "version": "1999.1.0"\n}\n' > "$CO/elide-toolchain/share/cosmo/cosmo.addon.json"
printf '#!/bin/sh\n' > "$CO/elide-toolchain/libexec/cosmocc/bin/cosmocc"; chmod +x "$CO/elide-toolchain/libexec/cosmocc/bin/cosmocc"
cp "$ROOT_DIR/src/cosmo/cosmocc" "$CO/elide-toolchain/bin/cosmocc"
tar -C "$CO" -cJf "$T/cosmo-old.tar.xz" elide-toolchain
assert_contains "$("$H" addon install cosmo --from "$T/cosmo-old.tar.xz" --no-verify 2>&1 || true)" "1999.1.0"
assert_fails test -e "$B/libexec/cosmocc"
printf '{\n  "addon": "cosmo",\n  "version": "2026.10.0"\n}\n' > "$CO/elide-toolchain/share/cosmo/cosmo.addon.json"
tar -C "$CO" -cJf "$T/cosmo.tar.xz" elide-toolchain
assert_fails "$H" addon install cosmo --from "$T/cosmo.tar.xz"     # no .sha256
assert_fails "$H" addon install cosmo --from "$T/safe-c.tar.xz" --no-verify   # not the cosmo add-on
assert_fails test -e "$B/libexec/cosmocc"
(cd "$T" && sha256sum cosmo.tar.xz > cosmo.tar.xz.sha256)
assert_contains "$("$H" addon install cosmo --from "$T/cosmo.tar.xz")" "installed cosmo add-on"
assert_ok test -x "$B/libexec/cosmocc/bin/cosmocc"
assert_ok test -x "$B/bin/cosmocc"
assert_contains "$("$H" addon install 2>&1 || true)" "cosmo"
rm -rf "$B/libexec/cosmocc" "$B/share/cosmo" "$B/bin/cosmocc"

# --- cfi (spec 2026-12-11 §4.4): no runtime, needs its add-on ------------------------------------
for t in $G $M; do : > "$SD/$t-cfi.cfg"; done
assert_fails "$H" env --target $M --sanitizer cfi
assert_contains "$("$H" env --target $M --sanitizer cfi 2>&1 || true)" "sanitizer-cfi"
assert_contains "$("$H" sanitizers --target $M)" "absent (required)"
mkdir -p "$B/sysroot/$M+cfi/usr/lib"
: > "$SD/$M-cfi.addon.cfg"
printf '{"sanitizer": "cfi", "version": "2026.10.0"}\n' > "$SD/cfi.addon.json"
out="$("$H" env --target $M --sanitizer cfi --format json)"
assert_eq "$(q ELIDE_SANITIZER)" "cfi"
assert_eq "$(q CC)" "$root/bin/$M-cfi-clang"
assert_eq "$(q CXX)" "$root/bin/$M-cfi-clang++"
assert_eq "$(q CMAKE_TOOLCHAIN_FILE)" "$root/share/elide-toolchain/cmake/$M-cfi.cmake"
assert_eq "$(q PKG_CONFIG_SYSROOT_DIR)" "$root/sysroot/$M+cfi"
assert_not_contains "$out" "ELIDE_SANITIZER_RUNTIME"
assert_not_contains "$out" "RUSTFLAGS"
assert_not_contains "$out" "-Zsanitizer"
out="$("$H" env --target $M --static --sanitizer cfi --format json)"
assert_eq "$(q LDFLAGS)" "-static" "--static is accepted with cfi on musl"
assert_contains "$("$H" sanitizers --target $M)" "installed (required)"
: > "$B/lib/clang/23/lib/$G/libclang_rt.cfi.so"   # never reported as a runtime for cfi
: > "$SD/$G-cfi.addon.cfg"; mkdir -p "$B/sysroot/$G+cfi/usr/lib"
assert_not_contains "$("$H" env --target $G --sanitizer cfi --format json)" "ELIDE_SANITIZER_RUNTIME"
rm -f "$B/lib/clang/23/lib/$G/libclang_rt.cfi.so"
printf '{"sanitizer": "cfi", "version": "1999.1.0"}\n' > "$SD/cfi.addon.json"
assert_fails "$H" env --target $M --sanitizer cfi
# unsupported targets: aarch64 and darwin bundles ship no cfi cfg
for t in aarch64-unknown-linux-musl aarch64-unknown-linux-gnu arm64-apple-darwin; do
  touch "$B/bin/$t.cfg"
  assert_fails "$H" env --target $t --sanitizer cfi
  assert_contains "$("$H" env --target $t --sanitizer cfi 2>&1 || true)" "cfi is not supported for $t"
  rm -f "$B/bin/$t.cfg"
done
# addon install sanitizer-cfi
A3="$T/a3"; mkdir -p "$A3/elide-toolchain/share/elide-toolchain/sanitizers"
printf '{"sanitizer": "cfi", "version": "2026.10.0"}\n' > "$A3/elide-toolchain/share/elide-toolchain/sanitizers/cfi.addon.json"
for t in $G $M; do : > "$A3/elide-toolchain/share/elide-toolchain/sanitizers/$t-cfi.addon.cfg"; done
tar -C "$A3" -cJf "$T/cfi.tar.xz" elide-toolchain
assert_ok "$H" addon install sanitizer-cfi --from "$T/cfi.tar.xz" --no-verify
assert_eq "$(q3() { "$H" env --target $M --sanitizer cfi --format json | python3 -c 'import json,sys; print(json.load(sys.stdin)["ELIDE_SANITIZER"])'; }; q3)" "cfi"
assert_contains "$("$H" addon install 2>&1 || true)" "sanitizer-cfi"

# --- check-cf (amendment 3): canned llvm-readelf output per file --------------------------------
CF="$T/cf"; mkdir -p "$CF"
cat > "$B/bin/llvm-readelf" <<'FAKE'
#!/bin/sh
# -h FILE -> Machine line from the file's MACHINE= line; -n FILE -> its NOTE= lines as properties.
case $1 in
  -h) sed -n 's/^MACHINE=\(.*\)/  Machine:                           \1/p' "$2" ;;
  -n) sed -n 's/^NOTE=\(.*\)/    Properties:    \1/p' "$2" ;;
esac
FAKE
chmod +x "$B/bin/llvm-readelf"
elf() { printf '\177ELF\n'; printf '%s\n' "$@"; }
elf "MACHINE=Advanced Micro Devices X86-64" "NOTE=x86 feature: IBT, SHSTK" > "$CF/x-ok"
elf "MACHINE=Advanced Micro Devices X86-64" "NOTE=x86 ISA needed: x86-64-baseline" "NOTE=x86 feature: SHSTK, IBT" > "$CF/x-ok2"
elf "MACHINE=Advanced Micro Devices X86-64" "NOTE=x86 feature: SHSTK" > "$CF/x-noibt"
elf "MACHINE=Advanced Micro Devices X86-64" > "$CF/x-none"
elf "MACHINE=AArch64" "NOTE=aarch64 feature: BTI, PAC, GCS" > "$CF/a-ok"
elf "MACHINE=AArch64" "NOTE=AArch64 feature: PAC" > "$CF/a-nobti"
elf "MACHINE=AArch64" "NOTE=aarch64 feature: BTI" > "$CF/a-btionly"
elf "MACHINE=RISC-V" > "$CF/riscv"
printf 'not elf\n' > "$CF/text"
cf() { "$H" check-cf "$@" 2>&1; echo "rc=$?"; }
assert_eq "$(cf "$CF/x-ok")" "$CF/x-ok: ok
rc=0"
assert_eq "$(cf "$CF/x-ok" "$CF/x-ok2" "$CF/a-ok")" "$CF/x-ok: ok
$CF/x-ok2: ok
$CF/a-ok: ok
rc=0"
assert_eq "$(cf "$CF/x-noibt")" "$CF/x-noibt: MISSING ibt
rc=1"
assert_eq "$(cf "$CF/x-none")" "$CF/x-none: MISSING shstk ibt
rc=1"
assert_eq "$(cf "$CF/a-nobti")" "$CF/a-nobti: MISSING bti
rc=1"
assert_contains "$(cf "$CF/x-ok" "$CF/x-noibt")" "$CF/x-ok: ok"
assert_contains "$(cf "$CF/x-ok" "$CF/x-noibt")" "rc=1"
# --require replaces the machine default
assert_eq "$(cf --require shstk "$CF/x-noibt")" "$CF/x-noibt: ok
rc=0"
assert_eq "$(cf --require=ibt --require shstk "$CF/x-noibt")" "$CF/x-noibt: MISSING ibt
rc=1"
assert_eq "$(cf --require bti "$CF/x-ok")" "$CF/x-ok: MISSING bti
rc=1"
assert_eq "$(cf --require pac "$CF/a-nobti")" "$CF/a-nobti: ok
rc=0"
# aarch64 default is bti alone; pac is opt-in
assert_eq "$(cf "$CF/a-btionly")" "$CF/a-btionly: ok
rc=0"
assert_eq "$(cf --require bti --require pac "$CF/a-btionly")" "$CF/a-btionly: MISSING pac
rc=1"
assert_eq "$(cf --require shstk -- "$CF/x-ok")" "$CF/x-ok: ok
rc=0"
# usage errors and non-ELF input: exit 2
assert_contains "$(cf)" "rc=2"
assert_contains "$(cf --require)" "rc=2"
assert_contains "$(cf --require gcs "$CF/x-ok")" "rc=2"
assert_contains "$(cf --bogus "$CF/x-ok")" "rc=2"
assert_contains "$(cf "$CF/text")" "not an ELF file"
assert_contains "$(cf "$CF/text")" "rc=2"
assert_contains "$(cf "$CF/missing")" "rc=2"
assert_contains "$(cf "$CF/riscv")" "use --require"
assert_contains "$(cf "$CF/riscv")" "rc=2"
assert_contains "$(cf "$CF/x-noibt" "$CF/text")" "rc=2"
assert_contains "$(cf "$CF/text" "$CF/x-noibt")" "rc=2"
assert_eq "$(cf --require bti "$CF/riscv")" "$CF/riscv: MISSING bti
rc=1"
rm -f "$B/bin/llvm-readelf"
assert_contains "$(cf "$CF/x-ok")" "rc=2"
assert_contains "$("$H" help)" "check-cf"

# doctor --sanitizers on a fake bundle: one generic fake compiler writes programs that print the
# right report for trip-<target>-<san>.c and run clean otherwise.
D="$T/doc/elide-toolchain"; DS="$D/share/elide-toolchain/sanitizers"
mkdir -p "$D/bin" "$DS"
cp "$ROOT_DIR/src/elide-toolchain" "$D/bin/elide-toolchain"; chmod +x "$D/bin/elide-toolchain"
echo 2026.10.0 > "$D/share/elide-toolchain/VERSION"
cat > "$D/bin/fakecc" <<'FAKE'
#!/bin/sh
out="" src=""
while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift ;; *.c|*.cpp) src=$1 ;; esac; shift; done
case ${src##*/} in
  trip-*-asan.c) r=heap-buffer-overflow ;; trip-*-tsan.c) r="${FAKE_TSAN:-data race}" ;;
  trip-*-ubsan.c) r="runtime error" ;; *) r="" ;;
esac
case ${src##*/} in trip-*-safestack.c) if [ "${FAKE_SAFESTACK:-}" = off ]; then
  printf '#!/bin/sh\nexit 1\n' > "$out"; else printf '#!/bin/sh\nexit 0\n' > "$out"; fi
  chmod +x "$out"; exit 0 ;;
esac
case ${src##*/} in trip-*-cfi.c)
  if [ "${FAKE_CFI:-}" = trap ]; then printf '#!/bin/sh\nkill -ILL $$\n' > "$out"; else printf '#!/bin/sh\necho reached\n' > "$out"; fi
  chmod +x "$out"; exit 0 ;;
esac
if [ -n "$r" ]; then printf '#!/bin/sh\necho "ERROR: %s"\nexit 1\n' "$r" > "$out"; else printf '#!/bin/sh\necho ok\n' > "$out"; fi
chmod +x "$out"
FAKE
chmod +x "$D/bin/fakecc"
for t in $G $M; do
  : > "$D/bin/$t.cfg"
  for d in clang clang++; do ln -s fakecc "$D/bin/$t-$d"; done
done
for c in $G-asan $G-tsan $G-msan $G-hwasan $G-safestack $M-ubsan $M-cfi; do
  : > "$DS/$c.cfg"; for d in clang clang++; do ln -s fakecc "$D/bin/$c-$d"; done
done
doc="$("$D/bin/elide-toolchain" doctor --sanitizers)"; rc=$?
assert_eq "$rc" "0" "doctor --sanitizers passes"
assert_contains "$doc" "ok    $G asan"
assert_contains "$doc" "ok    $G tsan"
assert_contains "$doc" "ok    $M ubsan"
assert_contains "$doc" "skip  $G msan: needs its add-on"
assert_contains "$doc" "skip  $G hwasan"
assert_contains "$doc" "ok    $G safestack"
assert_contains "$doc" "skip  $M cfi: needs its add-on"
# with the cfi add-on, the trip program must die with SIGILL before printing "reached"
: > "$DS/$M-cfi.addon.cfg"; printf '{"sanitizer": "cfi", "version": "2026.10.0"}\n' > "$DS/cfi.addon.json"
doc="$(FAKE_CFI="trap" "$D/bin/elide-toolchain" doctor --sanitizers)"; rc=$?
assert_eq "$rc" "0" "doctor passes a trapping cfi build"
assert_contains "$doc" "ok    $M cfi (add-on)"
doc="$("$D/bin/elide-toolchain" doctor --sanitizers)"; rc=$?
assert_eq "$rc" "1" "a cfi build that does not trap fails doctor"
assert_contains "$doc" "FAIL  $M cfi (add-on): the CFI check did not trap (exit 0)"
rm -f "$DS/$M-cfi.addon.cfg" "$DS/cfi.addon.json"
assert_not_contains "$("$D/bin/elide-toolchain" doctor)" "asan"
doc="$(FAKE_TSAN=nothing "$D/bin/elide-toolchain" doctor --sanitizers)"; rc=$?
assert_eq "$rc" "1" "a sanitizer that does not report fails doctor"
assert_contains "$doc" "FAIL  $G tsan: no 'data race' report"
doc="$(FAKE_SAFESTACK=off "$D/bin/elide-toolchain" doctor --sanitizers)"; rc=$?
assert_eq "$rc" "1" "a safestack probe off the unsafe stack fails doctor"
assert_contains "$doc" "FAIL  $G safestack: SafeStack did not move"
assert_fails "$D/bin/elide-toolchain" doctor --bogus

rm -rf "$T"
finish
