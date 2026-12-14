#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# The cosmo add-on (docs/cosmo.md): pins and names, the clang wrapper's argv against a fake clang
# (--no-default-config, relocation, a path with a space), the front-ends' refusals, stage 66's tree
# assembly from fake zips (overlay, removals, modes, patch, fail-closed coverage), packaging, and
# scripts/verify/cosmo.sh judging a fake add-on. No compiler is downloaded, built or run.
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

# --- pins and names -----------------------------------------------------------------------------
assert_eq "$(cosmo_asset_name)" "elide-toolchain-2026.12.9-linux-amd64-cosmo.tar.xz"
assert_eq "$(cosmo_sources_asset_name)" "elide-toolchain-2026.12.9-cosmo-sources.tar.xz"
assert_eq "$(cosmo_frontends | xargs)" "cosmocc cosmoc++"
assert_eq "$(cosmo_addon_paths | xargs)" \
  "elide-toolchain/libexec/cosmocc elide-toolchain/share/cosmo elide-toolchain/bin/cosmocc elide-toolchain/bin/cosmoc++"
assert_contains "$(cosmo_addon_excludes | xargs)" "--exclude=elide-toolchain/libexec/cosmocc"
assert_contains "$(cosmo_addon_excludes | xargs)" "--exclude=elide-toolchain/bin/cosmoc++"
assert_eq "$(cosmo_pair_bundle_url darwin arm64)" \
  "https://github.com/elide-dev/toolchain/releases/download/v$COSMO_PAIR_BUNDLE/elide-toolchain-$COSMO_PAIR_BUNDLE-darwin-arm64.tar.xz"
for p in "linux amd64" "linux arm64" "darwin arm64"; do
  # shellcheck disable=SC2086
  assert_ok grep -Eq '^[0-9a-f]{64}$' <<< "$(cosmo_pair_bundle_sha256 $p)"
done
assert_eq "$(cosmo_pair_bundle_sha256 darwin amd64)" ""
# Every binary input and corresponding source: a unique file name, an https URL, a SHA-256.
for list in cosmo_inputs cosmo_sources; do
  assert_eq "$($list | awk 'NF != 3 || $2 !~ /^https:\/\// || $3 !~ /^[0-9a-f]{64}$/' | wc -l | xargs)" 0 "$list: FILE URL SHA256"
  assert_eq "$($list | awk '{print $1}' | sort -u | wc -l | xargs)" "$($list | wc -l | xargs)" "$list: unique files"
done
assert_eq "$(cosmo_inputs | wc -l | xargs)" 4
assert_contains "$(cosmo_inputs | awk '{print $2}' | xargs)" "superconfigure/$COSMO_SUPERCONFIGURE_TAG/x86_64-gcc.zip"
assert_contains "$(cosmo_sources | awk '{print $2}' | xargs)" "jart/superconfigure/archive/$COSMO_SUPERCONFIGURE_REV.tar.gz"
assert_contains "$(cosmo_sources | awk '{print $2}' | xargs)" "jart/gcc/archive/$COSMO_GCC_REV.tar.gz"
for lib in binutils gmp mpfr mpc isl; do
  assert_contains "$(cosmo_sources | awk '{print $1}' | xargs)" "$lib-" "corresponding source: $lib"
done
j="$(cosmo_addon_json)"
assert_eq "$(python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["addon"], d["version"], d["cosmoccVersion"], len(d["sources"]), d["sourcesAsset"])' <<< "$j")" \
  "cosmo 2026.12.9 $COSMOCC_VERSION 7 $(cosmo_sources_asset_name)"
assert_ok grep -q '^  "version": "2026.12.9",$' <<< "$j"   # one key per line for the sed readers
assert_ok env BUILD_COSMO=yes bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/cosmo.sh'; cosmo_enabled"
assert_fails env BUILD_COSMO=no bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/cosmo.sh'; cosmo_enabled"

# --- the clang wrapper --------------------------------------------------------------------------
W="$T/with space/elide-toolchain"
mkdir -p "$W/bin" "$W/libexec/cosmocc/libexec"
cat > "$W/bin/clang" <<'EOF'
#!/bin/sh
echo "prog=$0"
for a in "$@"; do echo "arg=$a"; done
EOF
chmod +x "$W/bin/clang"
install -m 0755 "$ROOT_DIR/src/cosmo/clang-wrapper" "$W/libexec/cosmocc/libexec/clang"
wroot="$(cd "$W" && pwd -P)"
args() { "$@" 2>&1 | sed -n 's/^arg=//p'; }
prog() { "$@" 2>&1 | sed -n 's/^prog=//p'; }
assert_eq "$(args "$W/libexec/cosmocc/libexec/clang" --target=x86_64 -c "a b.c" -o x.o)" \
  $'--no-default-config\n--target=x86_64\n-c\na b.c\n-o\nx.o' "wrapper argv: --no-default-config first, the caller's arguments kept"
assert_eq "$(prog "$W/libexec/cosmocc/libexec/clang" -c x.c)" "$wroot/bin/clang" "wrapper runs the bundle's clang"
# cosmocc calls it as $BIN/../libexec/clang; a symlink to it elsewhere still finds its bundle.
mkdir -p "$W/libexec/cosmocc/bin" "$T/links"
assert_eq "$(prog "$W/libexec/cosmocc/bin/../libexec/clang" -c x.c)" "$wroot/bin/clang"
ln -s "$W/libexec/cosmocc/libexec/clang" "$T/links/cosmo-clang"
assert_eq "$(prog "$T/links/cosmo-clang" -c x.c)" "$wroot/bin/clang" "wrapper through a symlink"
# Relocated: nothing of the old location.
mv "$T/with space" "$T/moved"
W="$T/moved/elide-toolchain"; moved="$(cd "$W" && pwd -P)"
assert_eq "$(prog "$W/libexec/cosmocc/libexec/clang" -c x.c)" "$moved/bin/clang" "relocated wrapper"
rm "$W/bin/clang"
"$W/libexec/cosmocc/libexec/clang" -c x.c >/dev/null 2>"$T/err"; rc=$?
assert_eq "$rc" 2 "wrapper without a bundle clang"
assert_contains "$(cat "$T/err")" "no clang at"

# --- the front-ends -----------------------------------------------------------------------------
F="$T/fe/elide-toolchain"
mkdir -p "$F/bin" "$F/share/elide-toolchain" "$F/share/cosmo" "$F/libexec/cosmocc/bin"
echo 2026.12.9 > "$F/share/elide-toolchain/VERSION"
cosmo_addon_json > "$F/share/cosmo/cosmo.addon.json"
cat > "$F/libexec/cosmocc/bin/cosmocc" <<'EOF'
#!/bin/sh
echo "prog=${0##*/}"
for a in "$@"; do echo "arg=$a"; done
EOF
chmod +x "$F/libexec/cosmocc/bin/cosmocc"
ln -s cosmocc "$F/libexec/cosmocc/bin/cosmoc++"
install_cosmo_frontends "$F"
for f in $(cosmo_frontends); do assert_ok test -x "$F/bin/$f"; assert_fails test -L "$F/bin/$f"; done
assert_eq "$(prog "$F/bin/cosmocc" -mclang x.c)" cosmocc "cosmocc runs the add-on's cosmocc"
assert_eq "$(args "$F/bin/cosmocc" -mclang -o "out" x.c)" $'-mclang\n-o\nout\nx.c' "arguments pass through unchanged"
assert_eq "$(prog "$F/bin/cosmoc++" x.cpp)" "cosmoc++" "cosmoc++ runs cosmoc++"
ln -s "$F/bin/cosmoc++" "$T/links/cosmoc++"
assert_eq "$(prog "$T/links/cosmoc++" x.cpp)" "cosmoc++" "a link keeps its own language"
refusal() { "$@" >/dev/null 2>"$T/err"; echo "$?"; }
cp "$F/bin/cosmocc" "$T/oddname"
assert_eq "$(refusal "$T/oddname" x.c)" 2 "unrecognized invocation name"
sed -i.bak 's/"version": "2026.12.9"/"version": "2026.12.8"/' "$F/share/cosmo/cosmo.addon.json"
assert_eq "$(refusal "$F/bin/cosmocc" x.c)" 2 "version skew"
assert_contains "$(cat "$T/err")" "2026.12.8"
assert_contains "$(cat "$T/err")" "2026.12.9"
mv "$F/share/cosmo/cosmo.addon.json.bak" "$F/share/cosmo/cosmo.addon.json"
assert_eq "$(refusal "$F/bin/cosmocc" x.c)" 0 "restored add-on"
mv "$F/libexec/cosmocc" "$T/cosmocc-away"
assert_eq "$(refusal "$F/bin/cosmoc++" x.cpp)" 2 "add-on not installed"
assert_contains "$(cat "$T/err")" "cosmo add-on not installed"
mv "$T/cosmocc-away" "$F/libexec/cosmocc"
mv "$T/fe" "$T/f e"
assert_eq "$(refusal "$T/f e/elide-toolchain/bin/cosmocc" x.c)" 2 "a path with a space"
assert_contains "$(cat "$T/err")" "path containing a space"
mv "$T/f e" "$T/fe"

# --- stage 66: tree assembly from fake zips ----------------------------------------------------
# shellcheck source=scripts/stages/66-cosmo.sh
source "$ROOT_DIR/scripts/stages/66-cosmo.sh"
assert_ok env BUILD_COSMO=yes bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/cosmo.sh'; source '$ROOT_DIR/scripts/stages/66-cosmo.sh'; stage_applies"
assert_fails env BUILD_COSMO=no bash -c "source '$ROOT_DIR/scripts/lib/common.sh'; source '$ROOT_DIR/scripts/lib/cosmo.sh'; source '$ROOT_DIR/scripts/stages/66-cosmo.sh'; stage_applies"
Z="$T/zips"; mkdir -p "$Z" "$T/patches/cosmocc"
# mkzip ZIP NAME:MODE:CONTENT... — entries with explicit Unix modes (CONTENT "->X": a symlink to X).
mkzip() {
  python3 -I - "$@" <<'EOF'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'w') as z:
    for spec in sys.argv[2:]:
        name, mode, content = spec.split(':', 2)
        info = zipfile.ZipInfo(name)
        info.create_system = 3
        if content.startswith('->'):
            info.external_attr = (0o120777 << 16)
            z.writestr(info, content[2:])
        else:
            info.external_attr = (0o100000 | int(mode, 8)) << 16
            z.writestr(info, content.replace('\\n', '\n'))
EOF
}
ape='MZqFpD=fake'
gx=libexec/gcc/x86_64-linux-cosmo/16.2.0 ga=libexec/gcc/aarch64-linux-cosmo/16.2.0
mkcosmocc() { # EXTRA_SPEC...
  mkzip "$Z/cosmocc-$COSMOCC_VERSION.zip" \
    'bin/cosmocc:755:#!/bin/sh\nuse_gcc\n' 'bin/cosmoc++:777:->cosmocc' "bin/mktemper:644:$ape" \
    "bin/tlscc:644:$ape" "bin/gmake:755:$ape" "bin/ctags:644:$ape" "bin/clang-format:755:$ape" \
    "libexec/clang:644:$ape" "x86_64-linux-cosmo/lib/libc.a:644:!<arch>" \
    "bin/x86_64-linux-cosmo-gcc:644:$ape" "bin/x86_64-linux-cosmo-c++:644:$ape" "$gx/ld:644:$ape" \
    "bin/aarch64-linux-cosmo-gcc:644:$ape" "$ga/ld:644:$ape" "bin/ape-m1.c:644:int main;" \
    'x86_64-linux-cosmo/lib/crt.o:644:\x7fELF' 'LICENSE.gpl3:644:GPL' 'README.md:644:readme' "$@"
  # The stand-in zip's own member manifest (the real one is src/cosmo/cosmocc-<ver>.members.sha256).
  python3 -I "$ROOT_DIR/scripts/cosmo-members.py" "$Z/cosmocc-$COSMOCC_VERSION.zip" > "$T/members.sha256"
}
export COSMO_MEMBERS_MANIFEST="$T/members.sha256"
mkcosmocc
# The manifest lists regular members only (no symlinks), sorted, as `<path> <sha256>`.
assert_contains "$(cat "$T/members.sha256")" "bin/mktemper $(printf '%s' "$ape" | sha256_of /dev/stdin)"
assert_not_contains "$(cat "$T/members.sha256")" "bin/cosmoc++"
assert_eq "$(cut -d' ' -f1 "$T/members.sha256")" "$(cut -d' ' -f1 "$T/members.sha256" | LC_ALL=C sort)" "the manifest is sorted"
assert_ok test -s "$ROOT_DIR/src/cosmo/cosmocc-$COSMOCC_VERSION.members.sha256"
assert_eq "$(cosmo_members_manifest)" "$T/members.sha256"
mkzip "$Z/x86_64-gcc-$COSMO_SUPERCONFIGURE_TAG.zip" "bin/x86_64-linux-cosmo-gcc:755:${ape}gcc" \
  "bin/x86_64-linux-cosmo-c++:755:${ape}c++" "bin/x86_64-linux-cosmo-g++:755:${ape}c++" \
  "bin/x86_64-linux-cosmo-cpp:755:$ape" "bin/x86_64-linux-cosmo-gcc-ar:755:$ape" \
  "$gx/ld:755:${ape}ld" "$gx/ld.bfd:755:${ape}ld"
mkzip "$Z/aarch64-gcc-$COSMO_SUPERCONFIGURE_TAG.zip" "bin/aarch64-linux-cosmo-gcc:755:${ape}gcc" \
  "bin/aarch64-linux-cosmo-g++:755:${ape}c++" "$ga/ld:755:${ape}ld" "$ga/ld.bfd:755:${ape}ld"
cat > "$T/patches/cosmocc/0001-test.patch" <<'EOF'
A stand-in for src/patches/cosmocc (the real one patches upstream's bin/cosmocc).

--- a/bin/cosmocc
+++ b/bin/cosmocc
@@ -1,2 +1,2 @@
 #!/bin/sh
-use_gcc
+LD_X86_64=gcc
EOF
asm() { (PATCHES_DIR="$T/patches" cosmo_assemble_tree "$1" "$Z") 2>"$T/asm.err"; }   # die exits
A="$T/tree"
asm "$A"; rc=$?
assert_eq "$rc" 0 "tree assembles: $(cat "$T/asm.err")"
assert_eq "$(cat "$A/bin/x86_64-linux-cosmo-gcc")" "${ape}gcc" "the overlay replaces cosmocc's GCC"
assert_eq "$(cat "$A/$gx/ld")" "${ape}ld" "the overlay replaces cosmocc's ld"
assert_ok test -x "$A/$gx/ld.bfd"
assert_ok test -x "$A/bin/aarch64-linux-cosmo-g++"
assert_ok test -e "$A/x86_64-linux-cosmo/lib/libc.a"   # Cosmopolitan's own, not overlaid
for f in bin/x86_64-linux-cosmo-cpp bin/x86_64-linux-cosmo-gcc-ar bin/gmake bin/ctags bin/clang-format; do
  assert_fails test -e "$A/$f"
done
assert_contains "$(cat "$A/libexec/clang")" "--no-default-config" "libexec/clang is the wrapper"
assert_ok test -x "$A/libexec/clang"
assert_ok test -x "$A/bin/mktemper"   # cosmocc 5.1.0 stores it 0644
assert_ok test -x "$A/bin/tlscc"
assert_fails test -x "$A/bin/ape-m1.c"
assert_fails test -x "$A/x86_64-linux-cosmo/lib/crt.o"
assert_ok test -L "$A/bin/cosmoc++"
assert_contains "$(cat "$A/bin/cosmocc")" "LD_X86_64" "src/patches/cosmocc applied"
# Fail closed when cosmocc ships a GCC/binutils file the overlay does not replace.
mkcosmocc "bin/x86_64-linux-cosmo-extra:644:$ape"
asm "$T/tree2"; rc=$?
assert_eq "$rc" 1 "an unreplaced GCC/binutils file fails the stage"
assert_contains "$(cat "$T/asm.err")" "bin/x86_64-linux-cosmo-extra"
# ... including binutils' <arch>-linux-cosmo/bin and lib/ldscripts tool dirs.
for extra in x86_64-linux-cosmo/bin/ld aarch64-linux-cosmo/bin/as x86_64-linux-cosmo/lib/ldscripts/elf_x86_64.x; do
  mkcosmocc "$extra:644:$ape"
  asm "$T/tree2-${extra//\//_}"; rc=$?
  assert_eq "$rc" 1 "an unreplaced $extra fails the stage"
  assert_contains "$(cat "$T/asm.err")" "$extra"
done
mkcosmocc
# A patch that no longer applies fails the stage.
sed -i.bak 's/^-use_gcc$/-use_clang/' "$T/patches/cosmocc/0001-test.patch"
asm "$T/tree3"; rc=$?
assert_eq "$rc" 1 "an unappliable patch fails the stage"
mv "$T/patches/cosmocc/0001-test.patch.bak" "$T/patches/cosmocc/0001-test.patch"
# A member whose content differs from the manifest fails closed, as do missing and extra members.
cp "$T/members.sha256" "$T/members.good"
sed -i.bak "s#^bin/mktemper .*#bin/mktemper $(printf '0%.0s' {1..64})#" "$T/members.sha256"
asm "$T/tree4"; rc=$?
assert_eq "$rc" 1 "a changed member fails the stage"
assert_contains "$(cat "$T/asm.err")" "changed bin/mktemper"
{ cat "$T/members.good"; echo "bin/vanished $(printf '0%.0s' {1..64})"; } > "$T/members.sha256"
asm "$T/tree5"; rc=$?
assert_eq "$rc" 1 "a missing member fails the stage"
assert_contains "$(cat "$T/asm.err")" "missing bin/vanished"
grep -v '^README.md ' "$T/members.good" > "$T/members.sha256"
asm "$T/tree6"; rc=$?
assert_eq "$rc" 1 "an unlisted member fails the stage"
assert_contains "$(cat "$T/asm.err")" "unexpected README.md"
cp "$T/members.good" "$T/members.sha256"
# A zip that no longer matches COSMOCC_SHA256 points the maintainer at the manifest diff.
out="$( (BUILD_DIR="$T/b" CACHE_DIR="$T/c" COSMOCC_URL="file://$Z/cosmocc-$COSMOCC_VERSION.zip" \
          COSMOCC_SHA256="$(printf '0%.0s' {1..64})" stage_main) 2>&1)"; rc=$?
assert_eq "$rc" 1 "a re-uploaded cosmocc zip fails the stage"
assert_contains "$out" "sha256 mismatch"
assert_contains "$out" "scripts/cosmo-members.py NEW.zip | diff $T/members.sha256 -"
# The real patch's context exists in upstream's bin/cosmocc only; check its shape here.
p="$ROOT_DIR/src/patches/cosmocc/0001-mclang-compile-when-linking.patch"
# shellcheck disable=SC2016 # literal $INTENT / $LD_AARCH64 in the patch text
assert_ok grep -q '^-if \[ \$INTENT = ld \]; then$' "$p"
# shellcheck disable=SC2016
assert_ok grep -q '^+      "\$LD_AARCH64" \\$' "$p"

# Packaging: only the add-on's paths.
D="$T/pkg/elide-toolchain"
mkdir -p "$D/libexec" "$D/share/cosmo" "$D/share/elide-toolchain" "$D/bin"
cp -pPR "$A" "$D/libexec/cosmocc"
cosmo_addon_json > "$D/share/cosmo/cosmo.addon.json"
echo 2026.12.9 > "$D/share/elide-toolchain/VERSION"
: > "$D/bin/clang"
install_cosmo_frontends "$D"
BUNDLE_DIR="$D" DIST_DIR="$T/dist" XZ_LEVEL=0 package_cosmo_addon 2>/dev/null
a="$T/dist/$(cosmo_asset_name)"
assert_file "$a"
assert_eq "$(cut -d' ' -f1 "$a.sha256")" "$(sha256_of "$a")"
listing="$(tar -tJf "$a")"
assert_contains "$listing" "elide-toolchain/libexec/cosmocc/libexec/clang"
assert_contains "$listing" "elide-toolchain/share/cosmo/cosmo.addon.json"
assert_contains "$listing" "elide-toolchain/bin/cosmoc++"
assert_not_contains "$listing" "elide-toolchain/bin/clang"$'\n'
assert_not_contains "$listing" "share/elide-toolchain/VERSION"
assert_contains "$(sed -n '/^stage_main()/,/^}/p' "$ROOT_DIR/scripts/stages/90-package.sh")" "cosmo_addon_excludes"

# --- scripts/verify/cosmo.sh judges a fake add-on ---------------------------------------------
# A fake bundle clang that loads bin/<x>.cfg unless --no-default-config (like the real one), and a
# fake cosmocc that "builds" scripts printing their compiler family; mode file LIAR makes -mclang
# silently use GCC (upstream 5.1.0's one-step behaviour), which verify must catch.
V="$T/verify"; VB="$V/out/elide-toolchain"
mkdir -p "$VB/bin" "$VB/share/elide-toolchain"
echo 2026.12.9 > "$VB/share/elide-toolchain/VERSION"
cat > "$VB/bin/clang" <<'EOF'
#!/bin/sh
cfg=yes
for a in "$@"; do
  case $a in --version) echo "clang version 99.1.2 (fake)"; exit 0 ;; --no-default-config) cfg=no ;; esac
done
if [ "$cfg" = yes ] && [ -f "${0%/*}/x86_64.cfg" ]; then echo "error: clang config file leaked" >&2; exit 1; fi
exit 0
EOF
chmod +x "$VB/bin/clang"
(cd "$V/out" && tar -cJf "$V/bundle.tar.xz" elide-toolchain)
VA="$V/addon/elide-toolchain"; C="$VA/libexec/cosmocc"
mkdir -p "$C/bin" "$C/libexec/gcc/x86_64-linux-cosmo/16.2.0" "$C/libexec/gcc/aarch64-linux-cosmo/16.2.0" "$VA/share/cosmo/licenses"
cat > "$C/bin/cosmocc" <<'EOF'
#!/bin/sh
# fake cosmocc (LD_X86_64: patched)
BIN=${0%/*} prog=${0##*/} clang=no out=a.out c=no src=""
while [ $# -gt 0 ]; do
  case $1 in -mclang) clang=yes ;; -o) out=$2; shift ;; -c) c=yes ;; -*) ;; *) src=$1 ;; esac
  shift
done
[ -f "$BIN/LIAR" ] && clang=no
lang=C; case $prog in *++) lang=C++ ;; esac
if [ "$clang" = yes ]; then
  "$BIN/../libexec/clang" -c "$src" || exit 1
  v=$("$BIN/../libexec/clang" --version | head -n 1) fam=clang
else
  v="GCC: (GNU) 16.2.0" fam=gcc
fi
if [ "$c" = yes ]; then
  d=${out%/*}; [ "$d" = "$out" ] && d=.
  mkdir -p "$d/.aarch64"; echo "$v" > "$out"; echo "$v" > "$d/.aarch64/${out##*/}"; exit 0
fi
printf '#!/bin/sh\necho "hello from cosmo %s (%s)"\n' "$lang" "$fam" > "$out"; chmod +x "$out"
echo "$v" > "$out.com.dbg"
EOF
chmod +x "$C/bin/cosmocc"
ln -s cosmocc "$C/bin/cosmoc++"
for f in bin/x86_64-linux-cosmo-g++ bin/aarch64-linux-cosmo-g++ bin/mktemper bin/tlscc bin/apelink bin/fixupobj \
         libexec/gcc/x86_64-linux-cosmo/16.2.0/ld.bfd libexec/gcc/aarch64-linux-cosmo/16.2.0/ld.bfd; do
  printf '#!/bin/sh\n' > "$C/$f"; chmod +x "$C/$f"
done
install -m 0755 "$ROOT_DIR/src/cosmo/clang-wrapper" "$C/libexec/clang"
for f in LICENSE.gpl2 LICENSE.gpl3 LICENSE.lgpl2 LICENSE.lgpl3 LICENSE.cosmopolitan; do echo license > "$VA/share/cosmo/licenses/$f"; done
cosmo_addon_json > "$VA/share/cosmo/cosmo.addon.json"
install_cosmo_frontends "$VA"
vpack() { BUNDLE_DIR="$VA" DIST_DIR="$V/dist" XZ_LEVEL=0 package_cosmo_addon 2>/dev/null; }
vrun() { ELIDE_CACHE_DIR="$V/cache" bash "$ROOT_DIR/scripts/verify/cosmo.sh" "$V/bundle.tar.xz" "$V/dist/$(cosmo_asset_name)" 2>&1; }
vpack; out="$(vrun)"; rc=$?
assert_eq "$rc" 0 "verify passes a well-behaved add-on: $(grep FAIL <<< "$out" | head -3)"
assert_contains "$out" "ok    cosmo cosmocc -mclang runs (relocated)"
assert_contains "$out" "ok    cosmo cosmoc++ (gcc) runs"
assert_contains "$out" "ok    cosmo -mclang ignores clang config files"
assert_contains "$out" "ok    cosmo refuses a path with a space"
touch "$C/bin/LIAR"; vpack; out="$(vrun)"; rc=$?
assert_eq "$rc" 1 "-mclang compiling with GCC is a failure"
assert_contains "$out" "FAIL  cosmo cosmocc -mclang runs: want 'hello from cosmo C (clang)'"
rm "$C/bin/LIAR"
sed -i.bak 's/--no-default-config //' "$C/libexec/clang"; vpack; out="$(vrun)"; rc=$?
assert_eq "$rc" 1 "a wrapper without --no-default-config is a failure"
assert_contains "$out" "FAIL  cosmo -mclang ignores clang config files"
mv "$C/libexec/clang.bak" "$C/libexec/clang"
printf '#!/bin/sh\n' > "$C/bin/gmake"; vpack; out="$(vrun)"; rc=$?
assert_eq "$rc" 1 "a shipped GNU make is a failure"
assert_contains "$out" "bin/gmake-shipped"
rm "$C/bin/gmake"; vpack
printf '#!/bin/sh\n' > "$C/bin/clang-format"; vpack; out="$(vrun)"; rc=$?
assert_eq "$rc" 1 "a shipped superconfigure clang-format is a failure"
assert_contains "$out" "bin/clang-format-shipped"
rm "$C/bin/clang-format"; vpack
echo 0000 > "$V/dist/$(cosmo_asset_name).sha256"
assert_fails vrun
finish
