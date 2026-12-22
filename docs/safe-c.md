# Safe C / Safe C++ add-on

[Safe C / Safe C++](https://github.com/safe-c-project/safe-c) is a clang that rejects C and C++
programs it cannot show to be memory safe: out-of-bounds access, use after free, double free,
leaks of owned memory, dangling references, nullable dereferences and more. The `safe-c` add-on
ships it aligned to the toolchain's LLVM 23, so code is checked against exactly the headers,
sysroots and target flags the bundle's own clang compiles with (issue #82).

The add-on is opt-in. Safe C never replaces or patches the bundle's default `clang`: several of its
changes act without `-fsafe-c`, and `-fsafe-cxx` fixes libc++'s bounded-iterator ABI, so it is a
separate binary.

**Checking is the supported use.** Run the front-ends with `-fsyntax-only` (for example as a CI
gate next to your normal build). Compiling with `-c` works but is unsupported; linking is not
supported (the add-on has no linker or runtimes of its own). Build your shipped code with the
bundle's normal `<triple>-clang`.

## Install

The add-on is a separate release asset for every bundle platform,
`elide-toolchain-<ver>-<os>-<arch>-safe-c.tar.xz` (+ `.sha256`). It must come from the same release
as the bundle: the front-ends refuse any other version.

```sh
elide-toolchain addon install safe-c        # GitHub release, then the R2 mirror; checksum and version checked
```

```yaml
- uses: elide-dev/toolchain/action@<sha>
  with:
    addon: safe-c                            # output `addon`: the installed asset name
```

Or extract it over the bundle: `tar -xJf <addon> -C <dir containing elide-toolchain/>`.

## Use

```sh
safecc  -fsyntax-only src/*.c                                  # default triple (gnu on Linux)
safec++ -fsyntax-only src/*.cpp
x86_64-unknown-linux-musl-safecc -fsyntax-only -Iinclude a.c   # any triple of the bundle
```

| Front-end | Runs |
|---|---|
| `bin/<triple>-safecc` | `libexec/safe-c/bin/clang --config=bin/<triple>.cfg -fsafe-c -iquote share/safe-c/safe-c-std -I share/safe-c/safe-c-types ARGS` |
| `bin/<triple>-safec++` | `libexec/safe-c/bin/clang++ --config=bin/<triple>.cfg -fsafe-cxx -std=c++20 -isystem share/safe-c/safe-cxx-std ARGS` |
| `bin/safecc`, `bin/safec++` | the same for the add-on's default triple (`defaultTriple` in `share/safe-c/safe-c.addon.json`) |

The front-ends are POSIX sh, resolve the bundle from their own location (relocatable, spaces in
paths are fine, symlinks to them work; a link named `safecc`/`safec++`/`<triple>-safecc` keeps that
meaning). A bundle without the add-on has no `safecc` at all. The front-ends exit 2 before running
anything when the install is damaged or partial (`safe-c add-on not installed`: the front-end is
there but `libexec/safe-c` is not), when the add-on belongs to another bundle version, or when the
triple has no cfg. A later `-std=` overrides `-std=c++20`. On macOS the SDK comes from `SDKROOT` or `xcrun`, as
for the bundle's clang. Safe C++ needs libc++: the Linux cfgs select the bundle's, macOS uses the
SDK's.

`share/safe-c/` holds Safe C's header sets: `safe-c-std/` (`#include "text.h"` and friends: owned
strings, vectors, maps, files), `safe-c-types/` (annotated redeclarations of common library APIs,
found before the library's own headers) and `safe-cxx-std/` (`<safe/fd.hpp>` and friends). The
add-on's clang has its own resource directory (`libexec/safe-c/lib/clang/23/`, with `safec.h` and
Safe C's API notes); on Linux it finds the bundle's libc++ headers through
`libexec/safe-c/include -> ../../include`.

The one driver-level opt-out is Safe C's own `-mllvm -safe-c-ownership=false` (skip the ownership
check for a file that does not follow its rules yet); the driver rejects other `-mllvm -safe-c-*`
switches that weaken a rule. See the upstream documentation for the language rules.

## Limits

- Checking only, as above. `-fsafe-c` and `-fsafe-cxx` also turn on Safe C's code-generation
  defaults (for example `-fcf-protection=full` on x86_64, PAC/BTI on aarch64); that matters only if
  you compile with them, which is unsupported.
- Safe C++ trusts thread-safety attributes that API notes attach (`SafeCXXThreadAttr`, implied in
  `libraryThreadKind`): an `.apinotes` file you add can mark declarations thread-safe. Use only API
  notes you trust.
- LLVM 23's ClangIR has more not-yet-implemented paths than LLVM main. Code that reaches one fails
  with `ClangIR code gen Not Yet Implemented`; that is a limitation, not a safety finding.
  `-mllvm -safe-c-ownership=false` turns the ClangIR-based ownership check off for that file.
- No musl-hosted or Windows add-on; one add-on per bundle platform (linux-amd64, linux-arm64,
  darwin-arm64) covering all of that bundle's triples.
- The fork follows Safe C releases, not every upstream commit.

## Source and build

The `safe-c` submodule pins `elide-tools/safe-c` branch `elide/23.x`: Safe C's changes on swiftlang
`stable/23.x` (which contains `llvmorg-23.1.6` and Apple's `-fbounds-safety`), with the port to the
LLVM 23 / ClangIR 23 APIs. The fork's `ELIDE.md` records the base commits, the excluded upstream
paths and how to re-sync. `versions.env` pins `SAFE_C_REV` (with `SAFE_C_REF`, `SAFE_C_VERSION`)
outside the generated pin block; moving it is its own pull request (gitlink and `SAFE_C_REV`
together).

The submodule has `update = none`: `git submodule update --init` and the main build never fetch it.
Check it out explicitly:

```sh
git submodule update --init --depth=1 --checkout safe-c
BUILD_SAFE_C=yes ./build.sh --only 65-safe-c
```

Stage 65 (`scripts/stages/65-safe-c.sh`) runs only with `BUILD_SAFE_C=yes` and reads nothing the
other stages build:

- **Compiler.** Linux: the released bundle `SAFE_C_BUILD_BUNDLE` (downloaded, checksum-verified
  against `SAFE_C_BUILD_BUNDLE_SHA256_<OS>_<ARCH>`), through its `<gnu triple>-clang`: glibc 2.17
  sysroot, static libc++, lld, `-march`/`-mtune` and the CET/BTI flag of the shipped tools. darwin:
  Xcode's clang with `CMAKE_OSX_DEPLOYMENT_TARGET=MACOS_MIN`, like stage 10's LLVM.
- **CMake.** `LLVM_ENABLE_PROJECTS=clang;mlir`, `CLANG_ENABLE_CIR=ON` (the ownership checks run on
  ClangIR), `LLVM_TARGETS_TO_BUILD=X86;AArch64`, Release without assertions or debug info, no
  shared libLLVM, `CLANG_VENDOR="Elide Safe C"`; only `install-clang-stripped` and
  `install-clang-resource-headers` are built. With a compiler launcher, LLVM PCH is off, and the
  build bundle's cfg is hashed into ccache's key (`CCACHE_EXTRAFILES`).
- **Package.** `dist/elide-toolchain-<ver>-<os>-<arch>-safe-c.tar.xz` (+ `.sha256`):
  `libexec/safe-c/`, `share/safe-c/` (headers, `licenses/LICENSE.TXT`, `safe-c.addon.json`) and the
  front-ends. Stage 90 excludes these paths from the main archive.

**Control-flow markers.** The binary is compiled with the CET/BTI flag, but the note survives only
if every linked input carries it. Stage 65 links a probe with the build bundle and records the
result in `safe-c.addon.json` (`cfMarkers`): `required` (the add-on's clang must carry the note;
checked), `unavailable` or `none` (darwin). A probe that does not compile or link fails the stage.
`unavailable` (the probe links without the note) is accepted only for a build bundle listed in
`SAFE_C_CF_UNMARKED_BUNDLES` in `versions.env`, whose runtimes and startup objects predate the
markers (2026.12.2); for any other build bundle the stage and the verify script fail. The note is
then absent and nothing claims it. Moving `SAFE_C_BUILD_BUNDLE` to a release with marked runtimes
makes the note required.

## Verification

`scripts/verify/safe-c.sh` extracts the add-on over the bundle it pairs with, under a path with a
space, and for every triple of the bundle:

- `tests/fixtures/safe-c/clean.c` and `clean.cpp` pass the checkers (`-fsyntax-only`, exit 0, no
  error); `clean.c` also compiles with `-c`.
- The canaries are rejected with the Safe C diagnostic on their `expect-error:` line (that text on
  an `error:` line of the output), taken from the
  fork's own tests: `oob.c` (out of bounds through a single pointer), `uaf.c` (use after free,
  ClangIR ownership), `dangling.cpp` (a reference outlives its local). A rejection for a missing
  header, an unknown option or a ClangIR not-yet-implemented path is a failure.
- The add-on's clang: no glibc requirement above 2.17 and no shared libstdc++/libgcc_s/libc++
  (Linux), the property note unless `cfMarkers` is `unavailable` for a build bundle listed in
  `SAFE_C_CF_UNMARKED_BUNDLES`, `minos` at most 11.0 (darwin).
- The front-ends refuse another bundle version and a partial install (exit 2).
- All of it again after moving the bundle to another path with a space.

`tests/unit/safe-c.test.sh` covers the front-ends' arguments (with a fake clang), the refusals,
triple selection by name, relocation, packaging and the verify script's judgement; no compiler is
built.

## CI

`job.safe-c.yml` runs on the `*-cipool` runners (linux-amd64, linux-arm64, darwin-arm64), for
same-repository code only: on pull requests and in the merge queue when the change classifier's
`safe_c` output selects it (the `safe-c` gitlink, `SAFE_C_*` lines of `versions.env`,
`scripts/stages/65-safe-c.sh`, `src/safe-c/`, `scripts/verify/safe-c.sh`, `tests/fixtures/safe-c/`,
the job's workflow, and the files it shares with the main build: `.gitmodules`, `build.sh`,
`vars.sh`, `scripts/lib/`, `scripts/verify/{hardening,checks,elf}.sh`, the cache pruner; those
also run the native matrix), on main pushes that change those, and on releases. The add-on builds from
the pinned fork and the pinned build bundle, so other native changes on main do not select it.
Those paths alone do not run the main native matrix. Outside releases ccache and downloads use the
usual scopes with a `-safe-c` suffix (`main-safe-c`, `review-<PR>-safe-c`; see [CI](ci.md)), so a
failed run resumes from its object cache; a release build uses the release pool's private,
disposable caches. When the same run builds a native bundle, the add-on uses
that bundle's version and is verified against it. Standalone checks use
`SAFE_C_BUILD_BUNDLE` for both. The compiler bootstrap pin remains unchanged. A release builds it on the disposable
release pool, verifies it over the bundle the same release just built, attests it with the other
release files and publishes it with its checksum; publication fails without all three.
