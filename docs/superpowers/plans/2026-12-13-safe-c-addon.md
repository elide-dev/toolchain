# Safe C add-on Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship Safe C / Safe C++ (elide-dev/toolchain#82), aligned to LLVM 23, as an opt-in add-on in the next release.

**Architecture:** Fork branch `elide-tools/safe-c@elide/23.x` (Safe C on swiftlang `stable/23.x`), pinned as a shallow submodule, built by a dedicated stage/job with the last released bundle, packaged as `-safe-c` add-on with POSIX sh front-ends over the main bundle's cfgs.

**Tech Stack:** LLVM/clang + MLIR/ClangIR (CMake/Ninja), Bash 4 stages, POSIX sh front-ends, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-12-13-safe-c-addon-design.md`

## Global Constraints

- NO local LLVM/clang/MLIR builds (OOM). Compile errors are found in CI. Git work, small single-file syntax checks with an existing clang (`-fsyntax-only` on one TU with the fork's headers) are allowed.
- Safe C never enters our default clang or `src/patches/llvm`.
- glibc 2.17 floor, macOS 11 floor, CET/BTI flags on the add-on's binaries; relocatable.
- Downloads checksum-verified (`fetch_pinned`); gitlinks and `versions.env` in sync.
- Front-ends POSIX sh (like `src/elide-toolchain`). Third-party notices preserved: Safe C is Apache-2.0 WITH LLVM-exception; record in THIRD_PARTY.md; ship its LICENSE.TXT.
- Commits in this repo: `git commit -s` (Sam Gammon <sam@elide.dev>); NEVER Co-Authored-By or AI attribution. In the fork, commits keep their upstream authors; our port commits use the same identity, no AI attribution.
- Pushes allowed only to `elide-tools/safe-c` branch `elide/23.x` (authorized fork). Nothing else is pushed by implementers.
- Safe C-only changes must not trigger the main native matrix (classifier class `safe-c`); never exempt compiler/runtime changes of the main bundle.

## Review Focus

1. Front-ends from a relocated bundle (space in path) and when the add-on is not installed (clear error, non-zero).
2. A consumer passing `-c`/`-o` (compile) instead of `-fsyntax-only`: works, documented as unsupported.
3. aarch64 Linux and darwin-arm64 add-ons build and pass the same checks, not only x86_64.
4. The canaries fail for the right reason (Safe C diagnostic text), not for a missing header.
5. Main-bundle version skew: the add-on from release N used with bundle N only; the front-end refuses a mismatched bundle version (manifest check).

---

### Task 1: Port branch `elide/23.x` in `elide-tools/safe-c`

**Files (fork repo):** branch `elide/23.x` from the swiftlang `stable/23.x` commit that contains `llvmorg-23.1.6`.

- [ ] **Step 1:** Using the scratch repo `/tmp/safec-port.GqR31n` (remotes and trial worktrees already set up; see its logs), create the branch at the chosen swiftlang `stable/23.x` commit (record its SHA), then bring Safe C's changes from `safe-c-project/safe-c@main` (record SHA) as a small series: (a) core compiler (`clang/include`, `clang/lib`, `clang/tools`, `clang-tools-extra`, `llvm/` passes, `clang/lib/Headers` safe-c headers/apinotes, `clang/test` Safe C tests), (b) `safe-c-std/`, `safe-cxx-std/`, `safe-c-types/`, wrapper scripts from `clang/utils/safe-c*/` (scripts only, no corpora), LICENSE/README notes. Exclude corpora (Juliet, CVE cases, ports), docs site, Lean proofs, playground, `.github/`.
- [ ] **Step 2:** Resolve the 17 conflicted files by keeping both sides' intent; fix obvious 23-vs-24 API drift you can see by reading (renames, signatures, missing includes, CIR ops `PtrAnnotationOp`/`VarAnnotationOp`: add or adapt). For each file, a `-fsyntax-only` check is not possible without generated `.inc` files; instead grep every new API use against the base and list unresolved ones in the report.
- [ ] **Step 3:** Add `ELIDE.md` at the fork root: base SHAs, how to re-sync (rebase the series onto newer `stable/23.x` / newer Safe C), the excluded paths.
- [ ] **Step 4:** Push `elide/23.x` to `git@github.com:elide-tools/safe-c.git`. Report the head SHA.

### Task 2: In-repo add-on (stacked PR on top of the #77/#78/#84 batch)

**Files:**
- Create: `scripts/stages/65-safe-c.sh`, `scripts/lib/safe-c.sh`, `src/safe-c/safecc` (POSIX sh front-end, installed under both C and C++ names and per-triple names), `tests/fixtures/safe-c/{clean.c,clean.cpp,oob.c,uaf.c,dangling.cpp}`, `scripts/verify/safe-c.sh`, `tests/unit/safe-c.test.sh`, `.github/workflows/job.safe-c.yml`, `docs/safe-c.md`
- Modify: `.gitmodules` + gitlink `safe-c` (shallow, `update = none` or equivalent so the main build never fetches it), `versions.env` (`SAFE_C_BUILD_BUNDLE` version + per-platform sha256, `SAFE_C_REF`), `vars.sh` (`BUILD_SAFE_C=no`), `build.sh` stage list, `scripts/stages/00-sources.sh` (pin check tolerant of uninitialised `safe-c` unless `BUILD_SAFE_C=yes`), `scripts/stages/90-package.sh` (add-on archive), `scripts/ci-changes.py` + `tests/test_ci_changes.py` (`safe-c` class), `.github/workflows/on.pr.yml`, `on.push.yml`, `on.release.yml` / `job.release-build.yml` (job + publish asset), `src/elide-toolchain` (`addon install safe-c`), `action/` (`addon: safe-c` input, `bun` rebuild of `action/dist/main.js`), `docs/reference.md`, `README.md` (one line), `THIRD_PARTY.md`, `docs/building.md` stage table

**Interfaces:** `BUILD_SAFE_C=yes ./build.sh --only 65-safe-c` builds using the released bundle `SAFE_C_BUILD_BUNDLE`; the package stage emits `dist/elide-toolchain-<v>-<os>-<arch>-safe-c.tar.xz`; front-end `<triple>-safecc [args]` == `libexec/safe-c/bin/clang --config=<bundle>/bin/<triple>.cfg -fsafe-c [args]` (`-fsafe-cxx` for `safec++`), refusing with exit 2 and `safe-c add-on not installed` when `libexec/safe-c` is absent.

- [ ] **Step 1:** Unit tests first: `tests/unit/safe-c.test.sh` checks the front-end's argument construction (via a fake clang printing its argv), the not-installed refusal, triple selection by invoked name, relocation with a space; `tests/test_ci_changes.py` cases: a diff touching only `safe-c`, `scripts/stages/65-safe-c.sh`, `src/safe-c/*` → class `safe-c` (no native matrix); a diff also touching `scripts/lib/platform.sh` → full native. Run → FAIL.
- [ ] **Step 2:** Implement front-end, classifier, helper/action `addon` support → unit tests PASS; `cd action && bun test` PASS; rebuild `action/dist/main.js` with pinned Bun.
- [ ] **Step 3:** Stage 65 + packaging + verify (`check_safe_c ROOT TRIPLE`: clean C/C++ pass with exit 0 under `-fsyntax-only`; `oob.c`, `uaf.c`, `dangling.cpp` rejected with Safe C diagnostics — exact substrings taken from the fork's tests for those rules; floor + CET/BTI note on `libexec/safe-c/bin/clang`; relocated copy).
- [ ] **Step 4:** CI job `job.safe-c.yml` on the three pools, triggered by the `safe-c` class or full native on main/release; release publishes the add-on asset with checksum and includes it in provenance like the sanitizer add-ons.
- [ ] **Step 5:** Docs (`docs/safe-c.md` detail, short reference/README lines, THIRD_PARTY), `mise run test`, `mise run lint`. Commit `feat(safe-c): ship Safe C / Safe C++ as an add-on aligned to LLVM 23 (#82)`.
