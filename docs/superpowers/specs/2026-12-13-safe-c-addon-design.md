# Safe C / Safe C++ add-on (#82)

Date: 2026-12-13. Status: approved in conversation (Sam: "our own fork is on LLVM 23", ship
in the next release, fork `elide-tools/safe-c`). ClangIR on: the implementer's default, not yet
confirmed by Sam; it keeps `-fsafe-c` ownership checks.

## Intent

Ship [Safe C / Safe C++](https://safe-c-project.github.io/) with the toolchain, aligned to
the toolchain's LLVM 23, so consumers can check C and C++ against exactly the headers,
sysroots and target flags our clang compiles with. Checking is the supported use for now.

## Findings (2026-12-13, git analysis, no build)

- Safe C is ~39k lines in clang (Sema, Analysis, CIR, a little CodeGen and two LLVM passes)
  on top of swiftlang `next` (LLVM 24-dev); it syncs upstream every few days.
- `-fsafe-c` needs Apple's `-fbounds-safety` (absent upstream) and, for ownership checks,
  ClangIR (`CLANG_ENABLE_CIR`, needs MLIR). `-fsafe-cxx` needs neither.
- swiftlang `stable/23.x` contains llvmorg-23.1.6 and already carries bounds-safety and the
  lifetime-safety backports; Safe C's core diff 3-way-applies there with 17 conflicting files
  (vs 48 on llvmorg-23.1.6).
- Several Safe C changes act without `-fsafe-c` (new `-Wnullability` sites, `&a[n]` under
  `-fsanitize=array-bounds`, HotColdSplitting), and `-fsafe-cxx` locks libc++ bounded-iterator
  ABI macros. Hence a separate binary, never our default clang.

## Approaches

1. Patch our production clang (`src/patches/llvm`): rejected, ungated behaviour changes and
   size; LLVM 23 lacks bounds-safety.
2. Repackage upstream Safe C releases: not aligned (LLVM 24-dev).
3. **Chosen:** fork branch `elide/23.x` in `elide-tools/safe-c` = Safe C's changes on swiftlang
   `stable/23.x`, built as a separate opt-in add-on.

## Design

- **Source:** shallow submodule `safe-c` pinned to `elide-tools/safe-c@elide/23.x`, not
  initialised by the main build. Re-syncs with Safe C upstream are separate PRs that move the pin.
- **Build:** stage `65-safe-c` (only with `BUILD_SAFE_C=yes`) builds `clang` with
  `LLVM_ENABLE_PROJECTS=clang;mlir`, `CLANG_ENABLE_CIR=ON`, targets X86;AArch64, against the
  *released* bundle named by `SAFE_C_BUILD_BUNDLE` (version + per-platform sha256 in
  `versions.env`): its clang/lld, gnu 2.17 sysroot and static libc++ on Linux, Xcode SDK with
  macOS 11 floor on darwin. Same CET/BTI flags as our tools.
- **Package:** `elide-toolchain-<v>-<os>-<arch>-safe-c.tar.xz` (+ `.sha256`), overlaying
  `libexec/safe-c/bin/clang` and its own resource dir `libexec/safe-c/lib/clang/23/`
  (incl. `safec.h` and the apinotes), `share/safe-c/` (safe-c-std, safe-cxx-std headers,
  licenses), and front-ends `bin/<triple>-safecc`, `bin/<triple>-safec++` plus `bin/safecc`,
  `bin/safec++` for the default triple. Front-ends use the main bundle's `<triple>.cfg`
  (sysroot, libc++ headers, target flags), add `-fsafe-c` / `-fsafe-cxx`, and are POSIX sh.
  Installed with `elide-toolchain addon install safe-c` and the Action's `addon` input.
- **Verify:** for every bundle triple, a clean C and C++ program passes the checker
  (`-fsyntax-only`), and canaries are rejected with Safe C's diagnostic: C out-of-bounds and
  use-after-free (ownership, CIR), C++ dangling reference. The add-on binary obeys the glibc
  2.17 floor and carries the CET/BTI note; relocation with a space in the path works.
- **CI:** job `safe-c` on the self-hosted pools (linux-amd64, linux-arm64, darwin-arm64),
  runs when the `safe-c` pin, `scripts/stages/65-safe-c.sh`, `src/safe-c/` or the safe-c verify
  files change, and on release. The change classifier gives Safe C-only diffs a `safe-c` class
  that skips the main native matrix. Cache scopes as for the main build.

## Non-goals

Safe C in the default clang; musl-hosted or Windows add-ons; compiling production code with
Safe C (allowed, unsupported); tracking every upstream Safe C commit.

## Left to the builder

Exact CMake cache; how the front-ends locate the main bundle cfg; ccache use in stage 65.
