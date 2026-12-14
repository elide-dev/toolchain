# SafeStack runtime, marked glibc startup objects, Bazel rules: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close elide-dev/toolchain#77, #78 and #84 in one PR (one native CI build).

**Architecture:** #77 adds `safestack` to the gnu compiler-rt runtime matrix and verifies it.
#78 rebuilds glibc 2.17's startup objects from the pinned CentOS source RPM with CET/BTI and
makes a `-z cet-report=error` / BTI-report link a standing stage-95 check. #84 adds a Bazel
module in `bzl/` that downloads a released bundle and registers cc toolchains.

**Tech Stack:** Bash 4 build stages, compiler-rt CMake, glibc 2.17 sources, clang 23/lld,
Bazel (bzlmod, rules_cc, platforms).

**Spec:** issue bodies of #77 and #78; `docs/roadmap.md` (control-flow paragraph);
`docs/superpowers/specs/2026-12-11-control-flow-hardening-design.md`;
`docs/superpowers/specs/2026-12-13-bazel-design.md` §4 (only §4 is in scope).

## Global Constraints

- NO full or heavy local builds (`./build.sh`, LLVM, runtimes, components). CI verifies. Small
  isolated compiles of single files with an existing clang in a `mktemp -d` dir are allowed.
- Preserve glibc 2.17 floor, macOS 11 floor, host ISA, relocatable paths, libc++ linkage, Linux
  fat ThinLTO archives, CET (`-fcf-protection=full`) / BTI (`-mbranch-protection=standard`).
- Downloads checksum-verified before use (`fetch_pinned`), pins in `versions.env`.
- Do not modify submodule contents; patches live in `src/patches/<component>/`.
- Sanitizer workloads need a clean case and an expected-failure canary.
- First-party files carry the SPDX header (`python3 scripts/source-notices.py`); third-party
  notices preserved (glibc is LGPL-2.1+ with the startup-file exception; record in THIRD_PARTY.md).
- Commits: `Signed-off-by: Sam Gammon <sam@elide.dev>` (authorized 2026-12-13 for this batch).
  NEVER add Co-Authored-By or any AI attribution trailer.
- Fast checks before push: `mise run test`, `mise run lint` (or `tests/run.sh`, shellcheck).

## Review Focus

1. Relocated bundle (path with a space): the safestack check and the cet-report link must work
   from `run_sanitizer_relocated_checks`-style moved trees, not just the build path.
2. aarch64 gnu: SafeStack runtime and the BTI report link must be checked on the arm64 pool, not
   only x86_64 (BTI report flag: `-z bti-report=error`; lld also needs `-z force-bti` absent).
3. glibc symbol floor: rebuilt `libc_nonshared.a`/`crt1.o` must not reference any symbol
   version newer than `GLIBC_2.17` (existing floor check must still pass on fixtures).
4. Shared and static gnu links (`Scrt1.o` for PIE, `crt1.o` static, `gcrt1.o` for `-pg`) all
   resolve the rebuilt objects; `-static` hello still runs.
5. Bazel rules on an unknown version without `sha256` must fail with a clear error (no TOFU).

---

### Task 1: SafeStack runtime (#77)

**Files:**
- Modify: `versions.env` (`SANITIZERS_LINUX_GNU`), `scripts/lib/sanitizers.sh`
  (`san_flag` → `safe-stack`, `san_runtimes safestack` → `safestack`; exclude safestack from
  `triple_variants`/add-ons and from wrappers that assume a report), `scripts/verify/sanitizers.sh`
- Create: `tests/fixtures/sanitizers/safestack.c`
- Test: `tests/unit/sanitizers.test.sh`, `docs/reference.md` sanitizer matrix row

- [ ] **Step 1:** Update unit expectations: `triple_sanitizers x86_64-unknown-linux-gnu` →
  `"asan lsan tsan msan ubsan safestack"`; aarch64 gnu → `"... ubsan safestack hwasan"` (keep
  the existing order rule); `crt_sanitizers_to_build` includes `safestack`; musl/darwin unchanged.
  Run `bash tests/unit/sanitizers.test.sh` → FAIL.
- [ ] **Step 2:** Implement the matrix change. Run the unit test → PASS.
- [ ] **Step 3:** Fixture `safestack.c`: a function with an address-taken local array; `main`
  compares `__builtin___get_unsafe_stack_ptr()` (via `<sanitizer/safestack_interface.h>`'s
  `__get_unsafe_stack_ptr`) against the array address and `__builtin_frame_address(0)`; exits 0
  when the array lives on the unsafe stack, 1 otherwise and prints `safestack: not applied`.
- [ ] **Step 4:** `check_safestack ROOT TRIPLE` in `scripts/verify/sanitizers.sh`, called from
  `run_sanitizer_checks` for gnu and from the relocated checks: (a) clean case: `<T>-clang
  -fsanitize=safe-stack` builds and runs the fixture → exit 0; (b) canary: the same fixture built
  without the flag must exit 1 with `safestack: not applied`; (c) the safe-stack executable's
  property note passes `cf_note_ok` for the CPU (linking the runtime must not clear CET/BTI).
  Skip safestack in `check_sanitizer_trips` (it has no report). `bash -n` + shellcheck clean.
- [ ] **Step 5:** Docs: sanitizer matrix row (gnu x86_64 + aarch64, runtime only, no add-on);
  close-out note referencing #77. Commit `feat(sanitizers): ship the SafeStack runtime for gnu (#77)`.

### Task 2: Marked glibc 2.17 startup objects (#78)

**Files:**
- Modify: `versions.env` (`GLIBC_SRPM_URL`, `GLIBC_SRPM_SHA256` for
  `glibc-2.17-326.el7_9.3.src.rpm` from `https://vault.centos.org/7.9.2009/updates/Source/SPackages/`;
  hash taken from that repo's source repodata, cross-checked by download),
  `scripts/stages/20-libc-gnu.sh`, `scripts/verify/hardening.sh`, `scripts/verify/checks.sh`,
  `docs/roadmap.md`, `docs/reference.md` (control-flow section), `THIRD_PARTY.md`
- Create: `scripts/lib/glibc-crt.sh` (build helpers), `src/glibc-crt/` (minimal config headers
  and a Makefile/file list replacing glibc's configure for these objects; SPDX: first-party files
  only)
- Test: `tests/unit/glibc-crt.test.sh`

**Interfaces:** Produces `build_glibc_crt SYSROOT CPU` (writes the seven files into
`SYSROOT/usr/lib`, replacing the RPM's) and removes those paths from `glibc-files.txt` so
`check_cf_markers` scans them as ours.

- [ ] **Step 1 (spike, local, small):** In a `mktemp -d`, extract the SRPM's tarball and RHEL
  patches (`rpm-extract.py` + `%prep` patch order from `glibc.spec`), then compile just the
  sources behind `crt1.o`/`Scrt1.o`/`gcrt1.o` (`csu/start.S` per arch, `csu/init-first`-free
  `csu/elf-init.c`, `csu/gmon-start.c`), `crti.o`/`crtn.o` (`sysdeps/<arch>/crti.S`, `crtn.S`),
  `libc_nonshared.a` (the `csu/Makefile` + `io/Makefile` `static-only-routines` list: elf-init,
  atexit, at_quick_exit, stat/fstat/lstat/stat64/fstat64/lstat64/fstatat/fstatat64, mknod,
  mknodat, stack_chk_fail_local, warning-nop) and `libpthread_nonshared.a`
  (`pthread_atfork`) with the stage-1 or host clang 23 plus `-fcf-protection=full`. Record the
  exact member list by `llvm-ar t` of the RPM's archives — the rebuilt archives must have the
  same members and the same defined/undefined symbols (`llvm-nm` diff). Write the findings
  (macros needed from `sysdep.h`, flags) into `src/glibc-crt/README.md`.
- [ ] **Step 2:** Unit test (no compiler needed): file list, member list and expected symbol
  table fixtures in `tests/unit/glibc-crt.test.sh` check `glibc_crt_members` and the
  exemption-list rewrite. Run → FAIL; implement `scripts/lib/glibc-crt.sh`; → PASS.
- [ ] **Step 3:** Stage 20 calls `build_glibc_crt` per gnu CPU after `flatten_glibc`, compiling
  with the stage-1 clang, `--target=<arch>-unknown-linux-gnu --sysroot=<staging>`,
  `-fcf-protection=full` (x86_64) / `-mbranch-protection=standard` (aarch64), no LTO (these are
  native-only objects), `-fno-stack-protector` where glibc builds them so. SRPM fetched with
  `fetch_pinned`. Stage 20 must still order before stage 30.
- [ ] **Step 4:** Verification in `scripts/verify/hardening.sh`: `check_glibc_crt_symbols` (the
  rebuilt objects define/require exactly the RPM's symbols — compare against a list stage 20
  stores in `$OUT_DIR/glibc-crt-symbols.txt`) and `check_cet_report_link ROOT TRIPLE`: for gnu,
  link `tests/fixtures/hello.c` (C) and `hello.cpp` (C++, libc++) dynamic PIE and `-static` with
  `-Wl,-z,cet-report=error` (x86_64) or `-Wl,-z,bti-report=error` (aarch64) → must link and
  run. Canary: the same link with a deliberately unmarked object (assemble a one-function `.s`
  without the property note) must FAIL. Call both from `checks.sh` next to `check_cf_markers`
  and from the relocated checks for one triple.
- [ ] **Step 5:** Docs: `docs/roadmap.md` moves the item to done; `docs/reference.md` states
  exactly what is verified (link-time property; not run-time enforcement); `THIRD_PARTY.md`
  records the SRPM and LGPL terms; `docs/building.md` stage-20 row. Commit
  `feat(glibc): mark the 2.17 startup objects with CET/BTI notes (#78)`.

### Task 3: Bazel rules (#84)

**Files:**
- Create: `bzl/MODULE.bazel` (module `elide_toolchain`, version from `versions.env`),
  `bzl/BUILD.bazel`, `bzl/extensions.bzl`, `bzl/private/{repo.bzl,releases.bzl,cc_toolchain_config.bzl,BUILD.bazel}`,
  `bzl/constraints/BUILD.bazel`, `bzl/platforms/BUILD.bazel`, `bzl/tests/` (example module:
  `MODULE.bazel` with `local_path_override(path = "..")`, `.bazelversion`, C/C++ targets),
  `scripts/gen-bazel-releases.py` (writes `bzl/private/releases.bzl` from `.sha256` assets),
  `.github/workflows/job.bazel-rules.yml` (GitHub-hosted ubuntu + the darwin pool; runs
  `bazel test //...` in `bzl/tests` against the latest release), `docs/bazel.md`
- Modify: `scripts/ci-changes.py` (`bzl/` is fast: it does not affect the bundle),
  `tests/test_ci_changes.py`, `.github/workflows/on.pr.yml`/`on.push.yml` (call the job),
  `docs/reference.md` Bazel paragraph (short, link to docs/bazel.md), `README.md` adoption line

**Interfaces:** `toolchain.bundle(version, urls = None, sha256 = None)`;
`toolchain.addon(name)` deferred (not in this PR; document as future). Repo
`@elide_toolchain_bundles` exposes `//:all` toolchains, one per triple of the host bundle;
`@elide_toolchain//constraints:libc` with `:gnu`/`:musl`; platforms
`@elide_toolchain//platforms:{linux_x86_64_gnu,linux_x86_64_musl,linux_aarch64_gnu,linux_aarch64_musl,darwin_arm64}`.

- [ ] **Step 1:** `tests/test_gen_bazel_releases.py`: given fixture `.sha256` files for
  2026.12.2, the generator emits `RELEASES["2026.12.2"]["linux-amd64"] == "<sha>"`; unknown
  version → extension `fail()` message contains `no sha256 for elide-toolchain <v>`. Run → FAIL.
- [ ] **Step 2:** Implement generator + `releases.bzl` populated for every published release
  (`gh release download --pattern '*.tar.xz.sha256'`). → PASS.
- [ ] **Step 3:** Repository rule: GitHub URL then the R2 mirror, `sha256` mandatory,
  `stripPrefix = "elide-toolchain"`; generated BUILD declares `cc_toolchain`s via
  `cc_toolchain_config.bzl` using `bin/<triple>-clang`, `<triple>-clang++`, `ld.lld`,
  `llvm-ar`, `llvm-nm`, `llvm-objcopy`, `llvm-strip`; features `thin_lto` (`-flto=thin` compile
  + link), `fat_lto_link` (`-Wl,--fat-lto-objects`), `opt`/`dbg`/`fastbuild`,
  `static_link_cpp_runtimes`; `cxx_builtin_include_directories` from the bundle (clang resource
  dir, `include/c++/v1`, `include/<triple>/c++/v1`, `sysroot/<triple>/usr/include`) with
  `%package(@elide_toolchain_bundles//)%`-relative paths so sandboxes stay relocatable.
- [ ] **Step 4:** `bzl/tests`: `cc_binary` hello C and C++ per libc, a `thin_lto` variant, and
  an `sh_test` that runs each binary and checks `readelf -n` for the CET note on x86_64. Local
  check allowed only as `bazel --host_jvm_args=-Xmx2g test --jobs=2 //...` in `bzl/tests`
  (downloads one bundle, compiles hello-world sized targets). → PASS.
- [ ] **Step 5:** CI job + classifier + docs. Commit `feat(bazel): add in-repo Bazel rules for the toolchain (#84)`.

### Task 4: Batch PR

- [ ] Rebase Tasks 1–3 on fresh `origin/main` in `/build/worktrees/native/batch-1`
  (branch `feat/safestack-crt-bazel-rules`), run `mise run test` and `mise run lint`, push, open
  ONE PR closing #77, #78, #84. Watch the native build; fix forward in the same PR.
