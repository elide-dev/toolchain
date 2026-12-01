#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
#
# Builds the Java FFM binding of the shipped libLLVM-C (seam/llvm-c/llvm_c.seam) as release assets:
#   llvm-c-ffm-<version>.jar, llvm-c-ffm-<version>-sources.jar and a .sha256 beside each.
# The jar holds only Myna's pure-Java outputs, LLVMFFM and LLVMConstants (package
# dev.elide.toolchain.llvm, Java 22+ FFM, compiled with --release 24); the Native Image outputs
# (LLVM, LLVMDirectives, LLVMForeignFeature, META-INF/native-image) are left out. Callers pass a
# SymbolLookup for lib/libLLVM-C.so.
#
# Reproducible: entries are sorted, stored uncompressed (no dependence on the host's zlib) and
# carry a fixed timestamp, and the manifest names no release version, so the jar's bytes depend
# only on the seam, MYNA_IMAGE and the javac of LLVM_C_FFM_JDK_URL (versions.env).
#
# Usage: llvm-c-ffm.sh <version> <output dir>
# Overrides: MYNA=<myna binary> instead of MYNA_IMAGE (it must report MYNA_VERSION);
#            LLVM_C_FFM_JAVA_HOME=<JDK> instead of the pinned JDK (other javac builds may emit
#            different class bytes).
set -euo pipefail
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
export ROOT_DIR
# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"

version="${1:?usage: llvm-c-ffm.sh <version> <output dir>}"
version="${version#v}"
mkdir -p "${2:?usage: llvm-c-ffm.sh <version> <output dir>}"
out="$(cd "$2" && pwd)"
seam_dir="$ROOT_DIR/seam/llvm-c"
pkg=dev/elide/toolchain/llvm
name="llvm-c-ffm-$version"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/gen" "$work/src/$pkg" "$work/classes"

# Myna: generate every output, then keep the two pure-Java FFM files.
if [ -n "${MYNA:-}" ]; then
  got="$("$MYNA" --version)"
  [ "$got" = "$MYNA_VERSION" ] || die "MYNA=$MYNA reports $got, want $MYNA_VERSION"
  "$MYNA" generate "$seam_dir/llvm_c.seam" --out "$work/gen" > "$work/myna.log"
else
  command -v docker >/dev/null 2>&1 || die "docker is required to run $MYNA_IMAGE (or set MYNA)"
  got="$(docker run --rm --network none "$MYNA_IMAGE" --version)"
  [ "$got" = "$MYNA_VERSION" ] || die "$MYNA_IMAGE reports $got, want $MYNA_VERSION"
  docker run --rm --network none --user "$(id -u):$(id -g)" \
    -v "$seam_dir:/seam:ro" -v "$work/gen:/out" "$MYNA_IMAGE" \
    generate /seam/llvm_c.seam --out /out > "$work/myna.log"
fi
cat "$work/myna.log"
fingerprint="$(awk '$1 == "generated" { print $3 }' "$work/myna.log")"
[ -n "$fingerprint" ] || die "myna printed no ABI fingerprint"
for f in LLVMFFM.java LLVMConstants.java; do
  [ -f "$work/gen/$f" ] || die "myna did not generate $f"
  cp "$work/gen/$f" "$work/src/$pkg/$f"
done

# javac: the pinned JDK unless overridden.
java_home="${LLVM_C_FFM_JAVA_HOME:-}"
if [ -z "$java_home" ]; then
  [ "$HOST_OS-$HOST_ARCH" = linux-amd64 ] || die "the pinned JDK is linux-amd64; set LLVM_C_FFM_JAVA_HOME"
  jdk_tgz="$CACHE_DIR/jdk/$(basename "${LLVM_C_FFM_JDK_URL//%2B/+}")"
  fetch_pinned "$LLVM_C_FFM_JDK_URL" "$LLVM_C_FFM_JDK_SHA256" "$jdk_tgz"
  mkdir -p "$work/jdk"
  tar -xzf "$jdk_tgz" -C "$work/jdk" --strip-components=1
  java_home="$work/jdk"
fi
"$java_home/bin/javac" -version
"$java_home/bin/javac" --release 24 -encoding UTF-8 -Xlint:all,-restricted -Werror \
  -d "$work/classes" "$work/src/$pkg/LLVMFFM.java" "$work/src/$pkg/LLVMConstants.java"

python3 -I - "$work" "$out" "$name" "$MYNA_VERSION" "$fingerprint" "$ROOT_DIR" <<'PY'
import hashlib, sys, zipfile
from pathlib import Path

work, out, name, myna, fingerprint, root = sys.argv[1:]
work, out, root = Path(work), Path(out), Path(root)
STAMP = (1980, 2, 1, 0, 0, 0)  # DOS time has no zone; 1980-02-01 avoids underflow when shifted.
manifest = (
    "Manifest-Version: 1.0\r\n"
    "Created-By: elide-toolchain scripts/llvm-c-ffm.sh\r\n"
    "Automatic-Module-Name: dev.elide.toolchain.llvm\r\n"
    "Implementation-Title: llvm-c-ffm\r\n"
    f"Myna-Version: {myna}\r\n"
    f"Seam-ABI-Fingerprint: {fingerprint}\r\n"
    "\r\n"
).encode()
licenses = {f"META-INF/{n}": (root / n).read_bytes() for n in ("LICENSE", "LICENSE-APACHE", "LICENSE-MIT")}

def entries(base):
    found = {p.relative_to(base).as_posix(): p.read_bytes() for p in base.rglob("*") if p.is_file()}
    return {**found, **licenses}

def write(path, files):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        def add(arcname, data, mode=0o644):
            info = zipfile.ZipInfo(arcname, STAMP)
            info.create_system = 3  # unix, so external_attr is the file mode
            info.external_attr = (0o040000 | 0o755 if arcname.endswith("/") else 0o100000 | mode) << 16
            z.writestr(info, data)
        add("META-INF/", b"")
        add("META-INF/MANIFEST.MF", manifest)
        parts = (a.split("/")[:-1] for a in files)
        dirs = {"/".join(p[:i]) + "/" for p in parts for i in range(1, len(p) + 1)} - {"META-INF/"}
        for name_ in sorted(dirs | set(files)):
            add(name_, b"" if name_.endswith("/") else files[name_])
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    Path(str(path) + ".sha256").write_text(f"{digest}  {path.name}\n")
    print(f"{digest}  {path}")

write(out / f"{name}.jar", entries(work / "classes"))
write(out / f"{name}-sources.jar", entries(work / "src"))
PY
