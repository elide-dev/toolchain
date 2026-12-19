# LLVM C API seam

`llvm_c.seam` describes the C API of the libLLVM this toolchain ships, as a [Myna](https://github.com/elide-dev/myna) seam. Myna generates bindings from it: Java FFM for the JVM, Native Image's direct C API, and C and Rust declarations. The first consumer is the Native Image `bitcode` backend in elide-dev/graal, which authors LLVM bitcode, runs the new pass manager and emits objects in-process through these bindings.

| File | Role |
| --- | --- |
| `llvm_c.seam` | The seam: one `import` per bound C API function, `opaque` handle types, `enum` groups with their values. |
| `llvm_c_facade.c`, `libLLVM-C.map` | References every bound function, so a shared library linked from the static LLVM archives keeps exactly those functions and exports only `LLVM*`. |
| `build-libLLVM-C.sh` | Links `libLLVM-C.so.<major>.<minor>` from a toolchain's static archives with the facade. Stage 40 invokes it on Linux and stage 10 links the corresponding dylib on macOS. |

## What ships

- **Linux bundles** (`elide-toolchain-<version>-linux-{amd64,arm64}.tar.xz`): `lib/libLLVM-C.so.<major>.<minor>` (SONAME) and the `lib/libLLVM-C.so` symlink. It exports only `LLVM*`, needs only glibc (within the bundle's glibc floor), and links zlib and zstd statically from the archives LLVM itself was linked against; `llvm-config --system-libs` is not used because it records the build machine's paths (#59). The link uses `-z defs`, so nothing is left to fail at load time. Stage 95 builds and runs `tests/fixtures/llvm-c.c` against it.
- **macOS arm64 bundles** include `lib/libLLVM-C.dylib`, a relative symlink to `libLLVM-C.<major>.<minor>.dylib`. Its install name uses `@rpath`. The verifier checks the macOS 11 deployment floor, system dependencies and seam exports and runs the C fixture from a relocated directory.
- **Windows x86-64** gets `elide-toolchain-<version>-windows-amd64-llvm-c.tar.xz` with `elide-toolchain/lib/LLVM-C.dll`, the LLVM tools, C headers and import library. This package supports programs that call LLVM at build time. It does not include a Windows SDK or a system C/C++ compiler.
- **Release assets**, once per release: `llvm-c-ffm-<version>.jar`, `llvm-c-ffm-<version>-sources.jar` and a `.sha256` for each, built by `scripts/llvm-c-ffm.sh` in the linux-amd64 build job. The jar holds Myna's pure-Java FFM outputs, `dev.elide.toolchain.llvm.LLVMFFM` and `LLVMConstants`, compiled with `javac --release 24` (Java 22+ FFM; callers pass `--enable-native-access`). Myna's Native Image outputs (`LLVM`, `LLVMDirectives`, `LLVMForeignFeature`, `META-INF/native-image`) are not included. `LLVMFFM` binds through a `SymbolLookup` (or `System.load` of the host library followed by calls to its static methods); it does not locate the library itself.

The jar is reproducible: entries are sorted, stored uncompressed and timestamped 1980-02-01, and the manifest records the Myna version and ABI fingerprint but not the release version. Its sha256 therefore changes only with the seam, `MYNA_IMAGE` or the `LLVM_C_FFM_JDK_*` pin in `versions.env`. Myna publishes no standalone binary, so the build runs its generator image, pinned by digest. To build locally (linux-amd64, Docker; or `MYNA=<myna binary>`, `LLVM_C_FFM_JAVA_HOME=<JDK>`):

```sh
bash scripts/llvm-c-ffm.sh <version> <output dir>
```

The Java code is the same for every 64-bit Linux target. Its `ABI_FINGERPRINT` constant is the seam's `x86_64-unknown-linux-gnu` fingerprint: Myna gives `aarch64-unknown-linux-gnu` a different ABI class (unsigned `char`) even though no bound signature passes a `char` by value.

## Regenerating

All three generated files come from `scripts/llvm-c-seam.py`, which parses the toolchain's own `include/llvm-c` headers with its clang (`-ast-dump=json`) and compiles a small program to read the enum values. Regenerate after an LLVM update:

```sh
python3 scripts/llvm-c-seam.py --toolchain <elide-toolchain dir> --report
myna validate seam/llvm-c/llvm_c.seam
```

**Mapping rules:**
- Every non-variadic `LLVM*` function whose types map to Myna types becomes an `import`. This includes the target initializers declared from `llvm/Config/*.def`, but not the `static inline` `LLVMInitializeAll*` helpers, which have no symbol.
- `LLVMBool` is `i32`.
- `const char *` parameters are borrowed, read-only `ptr<char>`.
- Enum aliases (several names with one value) keep the first name.
- `--report` lists the skipped functions. For LLVM 23.1.4 and 23.1.6 (identical `llvm-c` headers) these are the four callback setters (fatal error, diagnostic and yield handlers) and the two `LLVMErrorTypeId` functions.
- Calls stay Native Image transitions (`native_leaf=false`). Many LLVM calls allocate, lock, or can reach a diagnostic or fatal-error handler.

Validated with Myna 0.23.0.
