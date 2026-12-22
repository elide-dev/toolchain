# Toolchain reference

A self-contained native toolchain: LLVM 23 (clang, clangd, lld, BOLT, Polly, and optional Flang + static `flang-rt` via `BUILD_FLANG=yes`), libc++ / libc++abi / libunwind, compiler-rt, and a full tree of pre-built static libraries (zlib-ng, zstd, libjpeg-turbo [libjpeg API v6.2; Neon SIMD enabled on arm64/aarch64 except under MSan, scalar C on x86-64], OpenBLAS [static LP64 BLAS/CBLAS/LAPACK/LAPACKE via `C_LAPACK`; fixed `HASWELL`/`ARMV8` targets (`GENERIC` under MSan), pthreads `NUM_THREADS=64` (`USE_THREAD=0 USE_LOCKING=1` under TSan); consumers embedding multiple copies should cap threads via `OPENBLAS_NUM_THREADS` and hide symbols with `-Wl,--exclude-libs,libopenblas.a`], AWS-LC, mimalloc, libsqlite3elide, and optionally Brotli, Snappy, LZ4, CRC32C, OpenSSL, zlib, SQLite, SQLCipher, Cap'n Proto, hiredis, LevelDB), all compiled with one consistent flags profile. Linux bundles carry two sysroots, fully static **musl** (with mimalloc built into `libc.a`) and **glibc 2.17**; macOS bundles carry a component overlay on top of the system SDK. It is built from source, one bundle per host OS/arch, and is used by Elide, Komodo, Bali (crema-jit) and GraalVM `native-image` builds (`--libc=musl`).

Releases are `elide-toolchain-<version>-<os>-<arch>.tar.xz`, each with a `.sha256` and a CycloneDX SBOM, on [GitHub Releases](https://github.com/elide-dev/toolchain/releases) (tags `vYYYY.M.N`; the month is not zero-padded, e.g. `v2026.9.0`), mirrored to `https://static.elideusercontent.com/toolchain/<version>/`.

## Bundles

| Bundle | Triples |
|---|---|
| `linux-amd64` | `x86_64-unknown-linux-musl`, `x86_64-unknown-linux-gnu` |
| `linux-arm64` | `aarch64-unknown-linux-musl`, `aarch64-unknown-linux-gnu` |
| `darwin-arm64` | `arm64-apple-darwin` |

Each bundle targets its own OS and architecture (no cross-OS or cross-arch targeting). The one exception is WebAssembly: every bundle compiles C for `wasm32-wasip1` and links with `wasm-ld` when you supply a WASI sysroot (see [WebAssembly](#webassembly)).

Floors:

- **glibc 2.17.** Every glibc-targeted binary, including the bundled clang and lld, references no symbol version newer than `GLIBC_2.17` (RHEL/CentOS 7, Amazon Linux 2, Ubuntu 14.04, Debian 8 and newer). The gnu sysroot is CentOS 7.9's final glibc 2.17 build (prebuilt RPMs pinned by SHA256 in `versions.env`) over current Linux UAPI headers. Code built against it sees glibc 2.17 headers, so newer interfaces (`getrandom`, `getentropy`, `statx`, …) are absent and libraries fall back to their syscall or `/dev/urandom` paths.
- **macOS 11.0** (`minos` <= 11.0).
- **Host ISA:** x86-64-v3 (AVX2) on amd64, `armv8.2-a+crypto+crc+dotprod` on arm64. The shipped tools are built with the same `-march` as the code they produce, so they need such a host.

Every target library (each sysroot's static archives) and the libc++ runtimes (`lib/<triple>/libc++.a`, `libc++abi.a`, `libunwind.a`) carry LLVM 23 ThinLTO bitcode, so downstream links are `-flto=thin` end to end with lld. On Linux, components, musl `libc.a`, the allocator libraries and libc++/libc++abi/libunwind are fat objects (native code plus bitcode in `.llvm.lto`), so they also link without LTO; darwin archives are pure bitcode (Mach-O has no fat objects); compiler-rt, glibc's own archives and hand-written assembly members are native only. The LLVM/clang development libraries in `lib/` (`libLLVM*.a`, `libclang*.a`) are host tool libraries and are native code, not bitcode. Consumers using Rust need a rustc whose LLVM major is **<=** the bundle's (`llvmMajor` in `manifest.json`).

Assets are named `elide-toolchain-<version>-<os>-<arch>.tar.xz` (`os` = `linux|darwin`, `arch` = `amd64|arm64`; macOS ships arm64 only), with one top-level directory, `elide-toolchain/`.

## Install

### GitHub Actions

```yaml
- uses: elide-dev/toolchain/action@<ref>
  with:
    version: latest                    # or 2026.11.5 / v2026.11.5
    target: x86_64-unknown-linux-gnu   # optional: exports CC, CXX, AR, ... for this triple
    github-token: ${{ github.token }}  # optional
    sanitizer: asan                    # optional (needs target): see Sanitizers
```

With no inputs it installs the latest bundle for the runner's OS/arch, exports `ELIDE_TOOLCHAIN_HOME` and adds `bin/` to `PATH`. Outputs: `home`, `version`, `targets`, `sanitizer-addon`, `addon`. `addon: safe-c` installs the [Safe C add-on](safe-c.md); `addon: cosmo` the [cosmo add-on](cosmo.md). Inputs for testing and mirrors: `archive` (local `.tar.xz`), `sanitizer-archive` and `addon-archive` (local add-on `.tar.xz`), `base-url`, `repo`, `os`, `arch`. `latest` is resolved via the Releases API, falling back to the R2 mirror.

### mise

```toml
[tools]
"github:elide-dev/toolchain" = "2026.11.5"
```

mise picks the asset by OS/arch and strips the single top-level directory, so `bin/` is found by default. If that auto-strip is ever unwanted, use the explicit form:

```toml
[tools]
"github:elide-dev/toolchain" = { version = "2026.11.5", bin_path = "elide-toolchain/bin" }
```

mise only provides `PATH`; use `elide-toolchain env` (below) for target settings. Sanitizer add-ons are separate release assets (`…-<os>-<arch>-sanitizer-<san>.tar.xz`). mise always picks the main bundle (its asset matcher scores both equally on OS/arch/format and breaks the tie by the shorter name; see `docs/notes/mise-assets.md`); install an add-on with `elide-toolchain addon install sanitizer-<san>`.

### Manual

```sh
v=2026.11.5; a=elide-toolchain-$v-linux-amd64.tar.xz
curl -LO https://github.com/elide-dev/toolchain/releases/download/v$v/$a
curl -LO https://github.com/elide-dev/toolchain/releases/download/v$v/$a.sha256
shasum -a 256 -c $a.sha256
tar -xJf $a
export ELIDE_TOOLCHAIN_HOME=$PWD/elide-toolchain PATH=$PWD/elide-toolchain/bin:$PATH
```

## Use

Invoke `<triple>-clang` / `<triple>-clang++`; clang loads `bin/<triple>.cfg`, which supplies `--target`, `--sysroot`, `-rtlib=compiler-rt`, `-unwindlib=libunwind`, `-stdlib=libc++` and `-fuse-ld=lld`. glibc 2.17 keeps `libpthread`, `libdl` and `librt` out of `libc`; the gnu sysroot's `libc.so` linker script pulls in `libpthread` and `libdl` as needed (as glibc 2.34+ does by merging them), so only `librt` users (`shm_open`, `timer_create`, …) must add `-lrt`. Plain `bin/clang` (and `clang --target=<triple>`) auto-loads the cfg too: plain `clang` loads the host's default-triple cfg, which is the gnu triple on Linux and the darwin triple on macOS. Pass `--no-default-config` for a bare clang. The bundle is relocatable. For fully static output use the musl triple with `-static`; static linking of the gnu triple is unsupported.

```sh
x86_64-unknown-linux-musl-clang hello.c -static -o hello
x86_64-unknown-linux-gnu-clang++ hello.cpp -o hello
```

**Environment.** `elide-toolchain env --target <triple>` prints `CC`, `CXX`, `AR`, `NM`, `RANLIB`, `PKG_CONFIG_LIBDIR`, `PKG_CONFIG_SYSROOT_DIR`, `CMAKE_TOOLCHAIN_FILE`, the Cargo linker variable, and (macOS) `SDKROOT`. Formats: `--format sh|github|json`; `--static` for static mode.

```sh
eval "$(elide-toolchain env --target x86_64-unknown-linux-gnu)"
```

**CMake.** `-DCMAKE_TOOLCHAIN_FILE=$ELIDE_TOOLCHAIN_HOME/share/elide-toolchain/cmake/<triple>.cmake`.

**pkg-config.** `PKG_CONFIG_LIBDIR=<sysroot>/usr/lib/pkgconfig` and `PKG_CONFIG_SYSROOT_DIR=<sysroot>` (set by `env --target`); every component installs its `.pc` file there.

**GraalVM native-image.** Linux bundles ship `<cpu>-linux-musl-gcc` / `-g++` (and `cc`, `c++`, `ar`, `ranlib`, `nm`, `strip`) as shims over clang and the llvm tools, so `native-image --libc=musl` works with `bin/` on `PATH`. The shims never add `-static`. For LTO into the shipped archives, give the final link `-flto=thin`: `-H:NativeLinkerOption=-flto=thin` (glibc: also `--native-compiler-path=<bundle>/bin/<triple>-clang`). Native Image's own object is machine code, so the LTO covers libc, libc++ and the components.

**Sanitizers.** See [Sanitizers](#sanitizers).

**Doctor.** `elide-toolchain doctor` compiles, links and runs a C and C++ hello world for every triple in the bundle. `doctor --sanitizers` also builds a clean C++ program and a known bug through every shipped sanitizer wrapper (with the add-on when installed) and checks the bug is reported. Other subcommands: `home`, `targets`, `version`, `flags` (see below), `check-cf`.

**check-cf.** `elide-toolchain check-cf [--require shstk|ibt|bti|pac]... FILE...` reads each ELF file's GNU property note with the bundle's `llvm-readelf` and prints one line per file, `FILE: ok` or `FILE: MISSING <features>`. Without `--require` it expects `shstk ibt` on x86-64 and `bti` on aarch64 (add `--require pac` for the informational PAC bit, which a program linking `libcrypto.a` does not keep); with it, exactly the features named. Exit status: 0 when every file has every required feature, 1 when one is missing, 2 on a usage error, a non-ELF input (archives included) or a machine with no default. It reports the marker only: it says nothing about whether the CPU, kernel and loader enforce it. See [Control-flow hardening](#control-flow-hardening).

**Link rules.** Linux archives are fat ThinLTO objects. A link without `-flto` (dev builds, GNU ld, an older rust-lld) uses their native code. For Linux targets the bundle's clang passes lld `--fat-lto-objects` on in-process links that have `-flto` (a local driver patch, [#13](https://github.com/elide-dev/toolchain/issues/13)), so a plain `-flto=thin` link uses the bitcode and components, libc and libc++ join cross-module optimization. Index-only links retain the archives' native code for distributed ThinLTO (see Bazel below). `-fno-fat-lto-objects` on the link turns the default off; `-Wl,--no-fat-lto-objects` also overrides an explicit linker opt-in. Compiles are unchanged: `-flto=thin` still emits plain bitcode unless you also pass `-ffat-lto-objects`. Three cases need the flag themselves: a Linux link that is LTO only because its inputs are bitcode (rustc `-Clinker-plugin-lto`: rustc never passes `-flto`), another clang, and an older bundle. Pass `-Wl,--fat-lto-objects` (or `-flto=thin -ffat-lto-objects` to clang). `elide-toolchain flags --target <triple> lto [--format json]` prints the complete set for each stage: `ELIDE_CFLAGS` for compiles, `ELIDE_LDFLAGS` for final links, `ELIDE_RUSTFLAGS` for rustc; archiving needs no flags (`llvm-ar`). To see what a link actually does, add `-###`: on Linux the `ld.lld` line shows `"--fat-lto-objects"` when the archives' bitcode is used. Bitcode needs LLVM at least the bundle's major: the bundle's clang/lld, or rust-lld from a rustc whose LLVM major is <= the bundle's. darwin archives are pure ThinLTO bitcode, so link them through the bundle's `<triple>-clang` (its cfg sets `-fuse-ld=lld`), not Apple's `ld64`, which fails loudly on them.

**Bazel.** The `elide_toolchain` module in `bzl/` registers a cc toolchain per bundle triple ([Bazel](bazel.md)). In your own cc toolchain, use the bundle's `<triple>-clang`/`-clang++` as the compiler and linker. Turn on ThinLTO with the `thin_lto` feature (`--features=thin_lto`) or with `-flto=thin` in `copts` and `linkopts`. Starting with 2026.11.5, Linux index-only links (`--thinlto-index-only[=path]` or the `-plugin-opt` alias, forwarded by `-Wl,` or `-Xlinker`) do not enable fat-object bitcode by default. Both joined and split plugin options are recognized, including Bazel's `-Wl,-plugin-opt,thinlto-index-only=path`; 2026.11.4 missed that split form. Project bitcode still participates in distributed ThinLTO; sysroot archives use their native members at indexing time, so `.imports` never gains their absolute archive-member paths ([#18](https://github.com/elide-dev/toolchain/issues/18)). Ordinary in-process links retain the fat-LTO default. Do not add `-ffat-lto-objects` or `-Wl,--fat-lto-objects` to distributed index actions: explicit opt-ins still win. On 2026.11.2 or 2026.11.4, pass `--linkopt=-fno-fat-lto-objects` as a workaround; `--linkopt=-Wl,--no-fat-lto-objects` also works when placed after an explicit linker opt-in. Ensure the option reaches the LTO indexing action in your cc toolchain. For in-process links that are LTO only through Rust bitcode, add `--linkopt=-Wl,--fat-lto-objects`. To check a target, inspect its link/index arguments with `bazel aquery`, then run them with `-###` added.

**SQLite for Elide.** `libsqlite3elide.a` is SQLite (`SQLITE_VERSION` in `versions.env`, aligned with the sqlite-jdbc jar Elide ships) with the [sqlite-jni](https://github.com/elide-tools/sqlite-jni) shim (`sqlite_*` entry points that Elide's Rust JNI layer forwards to) compiled into the amalgamation, built with `SQLITE_GVM_STATIC` and sqlite-jdbc's compile options (`MAX_ATTACHED=25`, `MAX_VARIABLE_NUMBER=250000`, `API_ARMOR`, FTS3/FTS5, RTREE, STAT4, geopoly, column metadata, update/delete limit; math functions off). The [Elide SQLite fork](https://github.com/elide-tools/sqlite/tree/a4ba0a65e682d22f1d489d326b6cdd0292dc0000) keeps destructor comparisons from producing references just before functions during optimization. The bundle keeps function and data sections, Linux fat ThinLTO and Darwin pure bitcode. It replaces sqlite-jni's release tarballs: `lib/libsqlite3elide.a` and `include/{sqlite3.h,sqlite3ext.h,sqlite3jni.h}` sit in each sysroot's `usr/`, with `sqlite3elide.pc`. `sqlite3jni.h` includes `<jni.h>`, which comes from the consumer's JDK.

C++ implies libc++ on every target; there is no libstdc++ in the bundle, so drop any `-lstdc++`. Linux gnu bundles also ship shared `libc++.so.1`, `libc++abi.so.1` and `libunwind.so.1` in `lib/<triple>/shared/` (glibc 2.17 floor, `$ORIGIN` runpath) for programs that load the C++ runtime at run time, such as GraalVM's Sulong. The cfg never selects them: C++ links stay static unless you pass `-L<bundle>/lib/<triple>/shared` and ship or `-rpath` the libraries yourself.

### AWS-LC Rust bindings

The default sysroots contain AWS-LC 5.19.0. The [Rust 1.20.0 wrapper](https://github.com/aws/aws-lc-rs/releases/tag/v1.20.0)
uses `aws-lc-sys` 0.48.0, whose bundled sources are 5.16.0. To link the
toolchain copy, generate bindings from the target's installed headers and
select [system mode](https://github.com/aws/aws-lc-rs/blob/v1.20.0/aws-lc-sys/README.md).
This requires CMake 3.20+, bindgen-cli (tested with 0.72.1) and libclang.
Use a fresh output directory per target and toolchain version.

```sh
target=x86_64-unknown-linux-gnu
prefix="$ELIDE_TOOLCHAIN_HOME/sysroot/$target/usr"
out="$(mktemp -d)"
cmake -S "$prefix/share/aws-lc-rust" -B "$out"
BINDGEN_EXTRA_CLANG_ARGS="--target=$target --sysroot=\"$prefix/..\"" \
  cmake --build "$out" --target rust_bindings
export AWS_LC_SYS_SYSTEM_DIR="$prefix"
export AWS_LC_SYS_SYSTEM_BINDINGS="$out/aws_lc_bindings.rs"
export AWS_LC_SYS_STATIC=1 AWS_LC_SYS_NO_PREFIX=1
cargo build --target "$target"
```

Scope these variables to the target build. Use the corresponding target
sysroot for libclang, especially for musl. Rebuild the ACCP JNI adapter
against the same headers and archives before adopting the bundle. Check
the linked version with `OpenSSL_version(OPENSSL_VERSION)` and run the
runtime TLS and ACCP tests on each target. Changing only the Cargo versions
leaves the vendored AWS-LC in use.

### WebAssembly

Every bundle's clang has the WebAssembly backend, and `lib/clang/<major>/lib/wasm32-unknown-wasip1/libclang_rt.builtins.a` holds compiler-rt's builtins for `wasm32-wasip1`. There is no cfg, front-end or sysroot for this target: the bundle ships no wasi-libc or WASI libc++. Pass a WASI sysroot, such as wasi-sdk's `wasi-sysroot-<version>.tar.gz`, yourself:

```sh
clang --target=wasm32-wasip1 --sysroot=/path/to/wasi-sysroot hello.c -o hello.wasm
```

clang links with the bundle's `wasm-ld` and the shipped builtins. The builtins are freestanding (built without a sysroot, as wasi-sdk builds them) and are native wasm code, not bitcode.

### Rust

For downstream projects using an Elide bundle built with LLVM 23.1.6 or 23.1.8, pin
`beta-2026-11-28`. This [Rust 1.101.0-beta.4 snapshot](https://static.rust-lang.org/dist/2026-11-28/channel-rust-beta.toml)
uses [LLVM 23.1.6](https://github.com/rust-lang/llvm-project/blob/08ec928a5bd1866f4008c8ad216166ca685fd380/cmake/Modules/LLVMVersion.cmake).
Set the dated channel in your project's `rust-toolchain.toml`.

```toml
[toolchain]
channel = "beta-2026-11-28"
```

The bundle ships the official Rust toolchain named by its `rustversion` file under
`rust/`. It includes `rustc`, `cargo` and `rustdoc` for the host, and std for every
bundle triple. Run `rust/bin/cargo` with `RUSTC=<bundle>/rust/bin/rustc`. To add
components to that toolchain through rustup, install the pin recorded in the
bundle with `rustup toolchain install "$(cat /path/to/elide-toolchain/rustversion)"`.
`manifest.json` also records the bundled toolchain under `rust`.

For cross-language LTO, set Cargo's target linker to the bundle's
`<triple>-clang` and use LLD.
`elide-toolchain flags --target <triple> lto` prints `ELIDE_RUSTFLAGS` with the
linker and LTO flags, including `-Clink-arg=-Wl,--fat-lto-objects` on Linux.
For musl, add `-C target-feature=+crt-static`. The gnu std passes `-lgcc_s`,
which the bundle's gnu sysroot resolves to static libunwind.

## Profile-guided layout, deduplication and memory hints

Design: `docs/superpowers/specs/2026-10-05-memprof-dedubb-design.md`. LLVM carries a few local patches (MemProf backports, DeduBB, the Linux fat-LTO link default), tracked in [#4](https://github.com/elide-dev/toolchain/issues/4) and `docs/notes/llvm-patches.md`. `elide-toolchain flags --target <triple> <mode>...` prints `ELIDE_CFLAGS`, `ELIDE_CXXFLAGS`, `ELIDE_LDFLAGS` and `ELIDE_RUSTFLAGS` (linker-plugin LTO) for each step below. Modes combine.

| Feature | Linux x86_64 | Linux aarch64 | macOS |
|---|---|---|---|
| Propeller (`bin/generate_propeller_profiles`) | yes (LBR profiles) | yes (SPE profiles, unverified) | no (ELF only) |
| DeduBB (code-size deduplication) | yes | yes (tail-call folds only) | no |
| MemProf profile collection | gnu only | no | no |
| MemProf use + `libelidealloc-shim` | yes | yes | shim forwards (no partitions) |

**Propeller.** Profiles come from `perf` with branch sampling (LBR on x86, SPE on arm64), recorded **by you on your own perf-capable hosts** with real workloads. The bundle ships the tool and compiler support; our CI cannot branch-sample and verifies from fixtures (`docs/notes/propeller-fixtures.md`).
```sh
eval "$(elide-toolchain flags --target x86_64-unknown-linux-gnu propeller-baseline)"   # labelled build
perf record -e cycles:u -j any,u -o perf.data -- ./app <workload>
generate_propeller_profiles --binary=./app --profile=perf.data --cc_profile=cc.txt --ld_profile=ld.txt
eval "$(elide-toolchain flags --target x86_64-unknown-linux-gnu propeller-use=cc.txt,ld.txt)"  # relink
```

**DeduBB** ([LCTES '26](https://dl.acm.org/doi/10.1145/3814943.3816169)) folds identical basic blocks across the whole program into jumps or calls to one copy. It is static: directives come from the labelled binary alone, with no profile needed. The patched compiler is unchanged unless you pass a directive file.
```sh
generate_propeller_profiles --binary=./app --dedubb_profile=dedubb.txt [--dedubb_subsequence]
eval "$(elide-toolchain flags --target x86_64-unknown-linux-gnu dedubb-apply=dedubb.txt)"     # relink
```
Add `--dedubb_cold_only --profile=perf.data` to fold only never-executed blocks, and combine with `propeller-use=` for one relink. Apply it to final links only, never to static archives you ship. Never collect profiles from a DeduBB binary.

**MemProf.** Collect on `x86_64-unknown-linux-gnu` (the only runtime upstream supports); use the profile on any triple. Hints need ThinLTO and an allocator: `libelidealloc-shim` (below).
```sh
eval "$(elide-toolchain flags --target x86_64-unknown-linux-gnu memprof-instrument)"; ./app   # memprof.profraw.<pid>
llvm-profdata merge memprof.profraw.* --profiled-binary ./app -o app.memprofdata
eval "$(elide-toolchain flags --target <triple> memprof-use=app.memprofdata)"
```
Only C++ `operator new` sites are hinted (not `malloc`, not Rust allocations). Rust binaries that link C++ through `-Clinker-plugin-lto` get hints for the C++ parts. Name profile and directive files by content hash: ThinLTO and compiler caches key on the path, not the contents.

**libelidealloc-shim** (`-lelidealloc-shim`, `elidealloc-shim.h`, `pkg-config elidealloc-shim`; gnu also needs `-lmimalloc`; musl links static, and its mimalloc lives in `libc.a`, with an empty `libmimalloc.a` stub and `mimalloc.pc` so `-lmimalloc` still resolves). Provides the tcmalloc-compatible `operator new(size_t, __hot_cold_t)` that MemProf calls, plus a small C API (`elidealloc_malloc(size, ELIDEALLOC_COLD, 0)`, `elidealloc_partition_of`, stats). Hint ≤ 63 goes to a dedicated COLD heap and ≥ 240 to a HOT heap. `notcold` (128) and `ambiguous` (222) stay with the stock allocator. The backend is mimalloc on Linux and `forward` on macOS. Tune with `ELIDEALLOC_COLD_MAX`, `ELIDEALLOC_HOT_MIN`, `ELIDEALLOC_{COLD,HOT}_RESERVE_MB`, `ELIDEALLOC_HOT_LARGE_PAGES`; `ELIDEALLOC_DISABLE=1` for A/B runs, `ELIDEALLOC_STATS=1` for counters at exit. ABI v1 is frozen (`src/elidealloc-shim/abi-v1.symbols`); allocation tokens will arrive as an additive v2.

**GraalVM native-image** Java code cannot take part (Graal compiles it). Separately built C/C++ (JNI libraries) can.

## Sanitizers

Design: [`docs/superpowers/specs/2026-10-05-sanitizer-variants-design.md`](superpowers/specs/2026-10-05-sanitizer-variants-design.md).

| Sanitizer | `*-linux-gnu` | `*-linux-musl` | `arm64-apple-darwin` |
|---|---|---|---|
| `asan` (+ leak checking) | runtime in bundle; add-on recommended | — | runtime (dylib) |
| `tsan` | runtime in bundle; add-on recommended | — | runtime (dylib) |
| `msan` | runtime in bundle; **add-on required** | — | — |
| `ubsan` (standalone + minimal) | runtime in bundle | runtime, fully static | runtime (dylib) |
| `lsan` (standalone) | runtime in bundle | — | — |
| `safestack` (`-fsanitize=safe-stack`; runtime only, no add-on) | runtime in bundle (x86_64 and aarch64) | — | — |
| `hwasan` | aarch64 only (kernel needs the tagged-address ABI) | — | — |
| libFuzzer (`-fsanitize=fuzzer`) | in bundle | — | in bundle |
| `cfi` (Clang CFI, trap mode, no runtime) | x86_64 only; **add-on required** | x86_64 only; **add-on required** | — |

SafeStack (`libclang_rt.safestack.a`, issue #77) reports nothing: it moves address-taken locals to a separate unsafe stack, so it has no add-on and no trip fixture. The verify stage checks that the fixture lands on the unsafe stack with the flag and not without it, and that linking the runtime keeps the CET/BTI note. musl is static-only by design, and ASan/TSan/MSan/LSan need dynamic linking, so on musl only UBSan (and, on x86_64, CFI, which has no runtime) is offered: sanitize on the gnu triple. CFI is described under [Control-flow hardening](#control-flow-hardening).

**Use.** `bin/<triple>-<san>-clang` / `-clang++` are wrappers that add the sanitizer to the triple's normal cfg (and, once installed, the add-on's instrumented sysroot and libc++); `share/elide-toolchain/cmake/<triple>-<san>.cmake` is the matching toolchain file. The helper sets it all up:

```sh
eval "$(elide-toolchain env --target x86_64-unknown-linux-gnu --sanitizer asan)"
# CC/CXX = the wrappers, CMAKE_TOOLCHAIN_FILE, PKG_CONFIG_* (add-on sysroot when installed),
# CARGO_TARGET_<T>_LINKER + CARGO_TARGET_<T>_RUSTFLAGS="-Zsanitizer=address -Zexternal-clangrt",
# ELIDE_SANITIZER, ELIDE_SANITIZER_RUNTIME (shared runtime, for LD_PRELOAD)
elide-toolchain sanitizers            # what is supported and installed
elide-toolchain doctor --sanitizers   # clean program + known bug through every wrapper
```

**Add-ons.** Each release also publishes, for linux-amd64 only (`SANITIZER_VARIANT_CPUS`), one archive per sanitizer, `elide-toolchain-<ver>-linux-amd64-sanitizer-{asan,tsan,msan}.tar.xz` (+ `.sha256`), with libc++/libc++abi and every component instrumented for that sanitizer, a mimalloc forwarding shim, and a sysroot `sysroot/<triple>+<san>/` that layers them over the normal one. Each extracts over the main bundle of the same version, independently of the others: `elide-toolchain addon install sanitizer-msan` (GitHub release, then the R2 mirror; checksum and version checked), the action's `sanitizer:` input, or `tar -xJf <addon> -C <dir containing elide-toolchain/>`. MSan needs its add-on (anything uninstrumented produces false positives), so on linux-arm64 use ASan, TSan or HWASan; ASan/TSan work without one but cannot see inside libc++ and the components. Add-ons are built on pushes to `main` and on releases, not on pull requests; locally, `BUILD_SANITIZER_VARIANTS=yes ./build.sh`. The same releases publish `…-linux-amd64-sanitizer-cfi.tar.xz` for both x86_64 triples (see [Control-flow hardening](#control-flow-hardening)).

**Caveats.**
- Sanitizers own `malloc`: do not link the main sysroot's `libmimalloc.a` (it overrides `malloc`) into a sanitized program; the add-ons' `libmimalloc.a` forwards `mi_*` to the sanitized libc allocator. Disable Rust's `mimalloc` global allocator in sanitizer builds.
- Rust (nightly): one runtime only. `env --sanitizer` uses clang's (`-Zexternal-clangrt`, linked by the wrapper); passing `-fsanitize` to the linker *and* letting rustc link its own runtime fails with duplicate symbols. MSan/TSan need `-Zbuild-std`.
- GraalVM native-image output cannot be sanitized with ASan/TSan/MSan/LSan (static, uninstrumented image with its own heap and signal handling). Sanitize the JNI/native libraries instead: in test executables on the gnu triple, or loaded by a JVM with `-shared-libsan` and `LD_PRELOAD=$ELIDE_SANITIZER_RUNTIME ASAN_OPTIONS=detect_leaks=0:handle_segv=0:allow_user_segv_handler=1`.
- ASan/TSan/MSan cannot link `-static`; `env --static --sanitizer` refuses everything but `ubsan` and `cfi`.
- darwin: clang links the sanitizer dylibs with an absolute rpath into the bundle, so sanitized test binaries do not survive moving the bundle.

## Control-flow hardening

Design: [`docs/superpowers/specs/2026-12-11-control-flow-hardening-design.md`](superpowers/specs/2026-12-11-control-flow-hardening-design.md).

**What is compiled in.** Every Linux object this project compiles is built with the control-flow flag for its CPU: `-fcf-protection=full` (Intel CET: `endbr64` landing pads and shadow-stack compatibility, noted as `IBT, SHSTK`) on x86_64, and `-mbranch-protection=standard` (BTI landing pads and PAC return-address signing, noted as `BTI, PAC`) on aarch64. Hand-written aarch64 assembly that does not sign its return address (aws-lc's s2n-bignum, ML-KEM and ML-DSA routines) carries `BTI` alone, so a program that links `libcrypto.a` keeps the BTI bit but not the PAC bit, which is informational. That covers the components (through the cflags profile), libc++/libc++abi/libunwind, compiler-rt (builtins, crt objects, sanitizer runtimes), the allocator libraries, the sanitizer and cfi add-ons, and the shipped LLVM tools. On x86_64, libunwind is built with `LIBUNWIND_ENABLE_CET` (which compiles in its shadow-stack unwinding) and compiler-rt with `COMPILER_RT_ENABLE_CET`. Both schemes are backward compatible: the added instructions are no-ops on CPUs without them. With LLVM 23, `-mbranch-protection=standard` also records Arm GCS in the note; this toolchain makes no claim about GCS. glibc 2.17's startup objects and support archives (`crt1.o`, `Scrt1.o`, `gcrt1.o`, `Mcrt1.o`, `crti.o`, `crtn.o`, `libc_nonshared.a`, `libpthread_nonshared.a`) are rebuilt by stage 20 from the pinned CentOS 7.9 source RPM with the same flag, landing pads added to their hand-written assembly (`endbr64` / `bti c`, and `bti jc` on aarch64's `_start`) and the property note; each defines and requires exactly the global symbols of the RPM file it replaces. Not marked: the rest of glibc's prebuilt files (the CentOS 7 RPMs: `libc.so.6`, the loader, `libc.a` and the other static archives), musl libc (`libc.a` and its startup objects), and darwin. The shipped LLVM tools are compiled with the flag too, but only the target libraries are checked.

**CFI without the add-on.** Every Linux bundle ships clang's default CFI ignorelist (`lib/clang/<major>/share/cfi_ignorelist.txt`), so `-fsanitize=cfi` and the `cfi-*` schemes compile for every Linux target, aarch64 included. Without the add-on, only your own code is checked: the shipped libc++ and components are not built with CFI, and the cross-DSO runtime (`libclang_rt.cfi*`) is not shipped. Stage 95 compiles a CFI object for each Linux triple; it does not link or run one outside the add-on.

**What is checked.** Stage 95 fails when a shipped object we built lacks the marker: every `.o` and archive member under `sysroot/<triple>/usr/lib`, `lib/<triple>` and `lib/clang/<major>/lib/<triple>` must have the GNU property note (`IBT, SHSTK` on x86_64; `BTI` on aarch64), and its bitcode (pure, or the `.llvm.lto` section of a fat object) must carry the module flags LTO turns into that note (`cf-protection-branch`/`cf-protection-return`, `branch-target-enforcement`/`sign-return-address`). Only glibc's prebuilt files and musl libc's own files are exempt; the rebuilt glibc startup objects are scanned like everything else. For each gnu triple, stage 95 also compiles `hello.c` and `hello.cpp` (libc++) with the flag above, links them as dynamic PIEs and `hello.c` with `-pg` (`gcrt1.o`) under `-z cet-report=error` (x86_64) or `-z bti-report=error` (aarch64) and runs them, links and runs a `-static` `hello.c` under the `=warning` form (every input it reports must be one of glibc's prebuilt static archives), checks that an assembly object without the note fails the same `=error` link, and compares the startup objects' symbol tables with the RPM's. This is checked in CI. It verifies the link-time property only. Run-time enforcement of CET or BTI is **not** verified: the CI hosts do not enforce it, glibc 2.17's own loader enforces neither, and enforcement depends on the CPU, kernel, loader and every linked input.

**Your own outputs.** The linker keeps the marker only if every input has it.

- Use lld's `-z cet-report=error` (x86_64) or `-z bti-report=error` (aarch64) as the qualification gate: it fails the link and names each unmarked input. Afterwards, `elide-toolchain check-cf <file>...` checks the note on what you ship (see [check-cf](#use)).
- With the bundled gnu sysroot, dynamic links pass that gate: glibc 2.17's startup objects and `*_nonshared.a` archives are rebuilt marked, and `libc.so.6` and the loader do not count (the linker takes the property from relocatable inputs only). `-static` gnu links do not: glibc's prebuilt `libc.a` (and `libpthread.a`, `libm.a`, ...) predates CET and BTI and is not rebuilt, so static gnu outputs stay unmarked; the gate names their members. Link dynamically against the gnu sysroot where the marker matters.
- `-z shstk` and `-z force-ibt` (or `-z force-bti`) set the mark whatever the inputs say, so the binary claims a protection its inputs may not have. The toolchain never passes them, and they should not be a consumer default.
- musl targets: the toolchain claims no shadow-stack support. musl's `setjmp`/`longjmp` and loader are not shadow-stack aware and musl libc is unmarked, so a static musl link is unmarked. Components on musl targets are still compiled with `endbr64` landing pads.
- Rust: stable rustc has no cf-protection flag and the shipped Rust std is not built with one, so Rust objects drop the mark. On nightly, `-Zcf-protection=full` together with `-Zbuild-std` keeps it.

**CFI add-on.** `elide-toolchain-<ver>-linux-amd64-sanitizer-cfi.tar.xz` holds libc++/libc++abi (`lib/<triple>/cfi/`) and every enabled component (`sysroot/<triple>+cfi/`) for both x86_64 triples, compiled with Clang CFI: `-fsanitize=cfi -flto=thin -fvisibility=hidden -fsanitize-cfi-icall-generalize-pointers`, trap mode (a failed check executes `ud2`: SIGILL, no message, no runtime). Its archives are static and pure ThinLTO bitcode, so links need lld and `-flto=thin`; `<triple>-cfi-clang`/`-clang++` and `share/elide-toolchain/cmake/<triple>-cfi.cmake` set that up; musl links are `-static`, as always on musl. Without the add-on the wrappers exit 2: an uninstrumented libc++ fails CFI's virtual-call checks. The allocator archives stay the main bundle's; CFI does not replace `malloc`. CFI is not offered for Rust, darwin or aarch64.

```sh
elide-toolchain addon install sanitizer-cfi    # or the action's `sanitizer: cfi`
eval "$(elide-toolchain env --target x86_64-unknown-linux-musl --static --sanitizer cfi)"
```

A CFI link takes the base bundle's fat-LTO archives (the allocators, glibc or musl) as native code: the add-on's config passes `-Wl,--no-fat-lto-objects`, because their bitcode is not built with split LTO units and lld refuses to mix the two. Do not pass `-Wl,--fat-lto-objects` to a CFI link. Pointer generalization (`-fsanitize-cfi-icall-generalize-pointers`) must match in every translation unit, so build all of your C and C++ with the wrapper. Your own code that is not compiled with CFI is not checked. Per-component exceptions, in order of preference (a fix; a `fun:`/`src:` ignorelist in `src/cfi/<component>.ignorelist.txt`; `-fno-sanitize=cfi-icall` for that component), are listed in [`src/cfi/README.md`](../src/cfi/README.md). Current exceptions: none. CI checks that every add-on archive carries CFI type metadata, that libc++ and every component run a clean workload, and that an indirect-call and a virtual-call canary die with SIGILL while the same sources built without CFI run to completion.

## Layout

```
elide-toolchain/
  bin/
    clang clang++ clang-cpp clangd ld.lld lld wasm-ld llvm-ar llvm-nm llvm-ranlib llvm-objcopy llvm-strip ...
    bmake ninja pkgconf                   # permissive host build drivers (stage 56)
    llvm-bolt perf2bolt merge-fdata llvm-profgen llvm-profdata llvm-dwarfdump llvm-dwp   (Linux)
    generate_propeller_profiles           # Propeller layout profiles + DeduBB directives (Linux)
    elide-toolchain                       # helper CLI (POSIX sh)
    <triple>.cfg                          # clang config per target triple
    <triple>-clang  -> clang
    <triple>-clang++ -> clang++
    <arch>-linux-musl-gcc, <arch>-linux-musl-g++   # Linux GCC-named shims
    <triple>-<san>-clang, <triple>-<san>-clang++   # sanitizer front-ends (POSIX sh)
  lib/
    clang/<major>/include/                # resource dir
    clang/<major>/lib/<triple>/libclang_rt.*   # Linux: builtins, crtbegin/crtend, profile, sanitizers, libFuzzer; memprof (x86_64 gnu)
    clang/<major>/lib/darwin/libclang_rt.*     # macOS
    clang/<major>/lib/wasm32-unknown-wasip1/libclang_rt.builtins.a   # every bundle
    <triple>/libc++.a libc++abi.a libunwind.a  # Linux
    <triple>/shared/libc++.so* libc++abi.so* libunwind.so*  # Linux gnu, for runtime loading only
    libLLVM-C.<major>.<minor>.dylib, libLLVM-C.dylib  # macOS arm64
    libLLVM-C.so.<major>.<minor>, libLLVM-C.so  # Linux: LLVM's C API as a shared library (seam/llvm-c)
  rust/                                   # official Rust toolchain of `rustversion`
    bin/ rustc cargo rustdoc ...
    lib/rustlib/<rust-triple>/lib/        # std for every bundle triple
  include/
    c++/v1/                               # libc++ headers (Linux)
    <triple>/c++/v1/__config_site
  sysroot/
    <arch>-unknown-linux-musl/usr/{include,lib}   # musl+mimalloc, kernel headers, components
    <arch>-unknown-linux-gnu/usr/{include,lib}    # glibc 2.17, kernel headers, components, libmimalloc.a
    <every sysroot>/usr/lib/libelidealloc-shim.a, usr/include/elidealloc-shim.h
    <arch>-apple-darwin/usr/{include,lib}         # macOS component overlay (no SDK)
  share/mk/                               # bmake system rules (sys.mk, resolved via @EXEDIR@/../share/mk)
  share/elide-toolchain/
    manifest.json
    sbom.cdx.json
    cmake/<triple>.cmake, cmake/<triple>-<san>.cmake
    sanitizers/<triple>-<san>.cfg         # sanitizer runtime layer
```

Windows x86-64 consumers of the LLVM C API can download
`elide-toolchain-<version>-windows-amd64-llvm-c.tar.xz` and its `.sha256`.
The archive contains `elide-toolchain/lib/LLVM-C.dll`, headers and LLVM command-line tools.
A Windows SDK and host compiler remain separate requirements for building applications.

Each release also carries `llvm-c-ffm-<version>.jar` and `llvm-c-ffm-<version>-sources.jar` (+ `.sha256`), a Java FFM binding of the host LLVM C library; see `seam/llvm-c/README.md`.

The [Safe C add-on](safe-c.md) (`…-<os>-<arch>-safe-c.tar.xz`, every platform; `elide-toolchain addon install safe-c`) adds `libexec/safe-c/` (its clang and resource directory), `share/safe-c/` and the `bin/[<triple>-]safecc`, `bin/[<triple>-]safec++` checkers.

The [cosmo add-on](cosmo.md) (`…-<os>-<arch>-cosmo.tar.xz`, every platform; `elide-toolchain addon install cosmo`) adds `libexec/cosmocc/` (cosmocc 5.1.0 with superconfigure's GCC/binutils; its `libexec/clang` runs this bundle's clang), `share/cosmo/` and the `bin/cosmocc`, `bin/cosmoc++` front-ends. Each release also carries `elide-toolchain-<ver>-cosmo-sources.tar.xz` (+ `.sha256`), the corresponding sources of its GPL/LGPL binaries.

A sanitizer add-on adds `lib/<triple>/<san>/` (instrumented libc++), `sysroot/<triple>+<san>/`, `include/<triple>/asan/` (asan) and `share/elide-toolchain/sanitizers/{<triple>-<san>.addon.cfg,<san>.addon.json}`; the cfi add-on has the same shape with `<san>` = `cfi` (no `include/`, and the farm keeps the main bundle's allocator archives).

`manifest.json` records the version, revision, host floors (`glibcFloor`, `march`), per-target libc and march/mtune, component versions, `llvmMajor`, `rust`, `buildTools` (`bmake`, `ninja`, `pkgconf` versions and relative paths), the cflags profile, and `features` (Propeller tool and pin, DeduBB, MemProf runtime targets and backports, shim ABI and per-triple backend, and `fatLto`: the Linux targets whose driver passes `--fat-lto-objects` on `-flto` links, plus the explicit link flag and opt-out; `wasm`: the WebAssembly triples, their builtins archives and `wasm-ld`, with `sysroot` set to `external`).

## Migrating from musl-toolchain

| Old (`$MUSL_HOME` = `…/1.2.5`) | New (`$ELIDE_TOOLCHAIN_HOME`) |
|---|---|
| `bin/clang`, `bin/llvm-bolt`, … | `bin/clang`, `bin/llvm-bolt`, … (unchanged names) |
| `lib/libz.a`, `lib/libcrypto.a`, `include/…` | `sysroot/<triple>/usr/lib/…`, `sysroot/<triple>/usr/include/…` |
| `x86_64-linux-musl/lib/libc++.a` | `lib/x86_64-unknown-linux-musl/libc++.a` |
| `lib/mimalloc-2.2/`, `lib/mimalloc-3.3/` | musl: built into `libc.a`; gnu/macOS: `sysroot/<triple>/usr/lib/libmimalloc.a` |
| `lib/clang/22/…` | `lib/clang/<llvmMajor>/…` (read `llvmMajor` from `share/elide-toolchain/manifest.json`) |
| `--sysroot=$MUSL_HOME/x86_64-linux-musl --gcc-toolchain=$MUSL_HOME` | `x86_64-unknown-linux-musl-clang` (cfg supplies everything) |
| `x86_64-linux-musl-gcc` | still present, as a shim over clang |
| `-lstdc++` | drop it; libc++ is implied |
| `musl-toolchain-<sha>-amd64.txz` | `elide-toolchain-<ver>-linux-amd64.tar.xz` |

Other changes to plan for:

- This is a clean break from the old layout; consumers migrate when they bump their pin.
- glibc 2.17 is the baseline for all consumers (Elide/WHIPLASH, Bali/crema-jit, Komodo).
- The default TLS library is AWS-LC 5.x (`libcrypto.a`, `libssl.a`); OpenSSL is off by default. The Elide ACCP fork (`elide-tools/amazon-corretto-crypto-provider`) must be synced to upstream `main` to build against AWS-LC v5.
- Host GCC is no longer part of the bundle; `musl-cross-make` is gone.

## Building from source

See [Building and verification](building.md).

## Flags

Component and consumer flags come from the `cflags/` submodule profiles: `cflags/cli/cflags.sh <os> <arch>`, then the `cflags.local/` overlay, then `-march`/`-mtune` from `versions.env`. Compile profiles (`base`, `linux`, `linux-amd64`, ...) apply to every compilation unit and intermediate link; binary profiles (`*-bin`) apply only to a consumer's final link. Both Linux libcs use the `linux-<arch>` profile. The toolchain layer (libc, runtimes, LLVM, mimalloc) keeps its own tuned flags.

The shared profiles enable strong stack canaries while retaining `-O3`, ThinLTO, PIC,
unwind information and full RELRO. Linux x86-64 follows `MARCH_AMD64` without extra
crypto/GFNI/RNG ISA switches; crypto libraries may still select optimized implementations
at runtime. Relative C++ vtables and aggressive constant merging are disabled. Rebuild
all component archives when adopting the 2026.11 profiles; do not reuse archives compiled
with the previous C++ ABI settings.

The GNU `libgcc_s.so` compatibility script groups libunwind with compiler-rt builtins,
so Rust's `-nodefaultlibs` links also resolve `__gcc_personality_v0` (including TSAN).
For TSAN hosted inside a JVM, set `TSAN_OPTIONS=ignore_noninstrumented_modules=1` to
avoid reports from the uninstrumented VM; this reduces coverage of those modules.

`clangd` comes from the same LLVM revision as clang. Stage 95 runs a real LSP session
from a renamed bundle under a path containing spaces, checking standard-library header
resolution, diagnostics, definition and rename for each target. LLVM license notices and
an explicit clangd SBOM entry accompany it.

See [AWS-LC Rust bindings](#aws-lc-rust-bindings) for current consumer requirements.

**glibc and DT_RELR.** `cflags/linux.txt` carries `-Wl,-z,pack-relative-relocs`, which makes lld emit a `GLIBC_ABI_DT_RELR` version need (glibc 2.36+). The build removes that flag for gnu triples whenever the glibc floor is below 2.36. Consumers applying the cflags profile themselves to gnu targets must drop it too, or their binaries will not load on older glibc.
