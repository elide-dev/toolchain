# Control-Flow Hardening Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Mark every Linux object we compile for CET (x86-64) or BTI/PAC (arm64), fail
verification when one is not, and ship a Clang CFI add-on for x86-64 Linux.

**Architecture:** A `hardening_flags` helper feeds the toolchain-layer builds through
`arch_flags`; components get the flag from the `elide-dev/cflags` profile. A readelf-based scan
in stage 95 enforces coverage. CFI rides the existing sanitizer add-on machinery as a fourth
variant named `cfi`, with its own layer cfg, no runtime and no allocator shim.

**Tech Stack:** Bash 4+ (`scripts/`), POSIX sh (`src/elide-toolchain`), TypeScript + pinned Bun
(`action/`), Python (`scripts/gen-manifest.py`), LLVM 23.1.6.

**Spec:** `docs/superpowers/specs/2026-12-11-control-flow-hardening-design.md`

## Global Constraints

- No local native builds (`./build.sh`, stage scripts, cmake of components): the host OOMs. Run
  only `mise run setup`, `mise run test`, `mise run lint`, `python3 scripts/source-notices.py`.
  CI is the native verification; never report a build, marker or CFI property as verified.
- Bash 4+ for `scripts/` and `tests/`; `src/elide-toolchain` stays POSIX sh.
- Do not edit submodule contents other than `cflags` (Task 2). Component fixes go in
  `src/patches/`.
- Keep the `cflags` gitlink and `versions.env` pin in sync via `scripts/bump-submodules.sh`.
- Preserve the glibc 2.17 floor, fat ThinLTO archives in the main bundle, libc++ linkage.
- Sanitizer-style workloads need a clean case and expected-failure canaries.
- New first-party files carry the Apache-2.0 OR MIT header (`scripts/source-notices.py`).
- Rebuild `action/dist/main.js` with the pinned Bun after any `action/` source change.
- Commits: the user's configured git identity, no `Signed-off-by` (the user certifies DCO
  themselves), no `Co-Authored-By` or any AI attribution. Do not push. Do not open PRs.
- Layer cfg for cfi, exactly: `-fsanitize=cfi`, `-flto=thin`, `-fvisibility=hidden`,
  `-fsanitize-cfi-icall-generalize-pointers`.
- Marker strings: x86-64 `IBT, SHSTK`; aarch64 `BTI, PAC`.

## Review Focus

1. A component archive with one hand-written assembly member lacking the marker: the scan must
   fail and name `archive(member)`, not pass because other members are marked (Task 3).
2. Duplicate member names inside one archive (musl-style `clone.lo` twice): each occurrence is
   scanned, as `check_bitcode` does with `llvm-ar xN` (Task 3).
3. `BUILD_SANITIZER_VARIANTS=no`: no cfi add-on paths leak into the main archive, and
   `<T>-cfi-clang` exits 2 with a message naming the add-on (Tasks 4, 5).
4. A CFI canary that "passes" because it crashed for another reason: the negative control must
   show the same source exits 0 without CFI (Task 6).
5. aarch64 and darwin bundles: no cfi wrapper, cfg, or manifest entry appears (Task 4).

---

### Task 1: `hardening_flags` for toolchain-layer builds

**Files:**
- Modify: `scripts/lib/platform.sh` (`arch_flags`, new `hardening_flags`)
- Test: `tests/unit/platform.test.sh`

**Interfaces:**
- Produces: `hardening_flags TRIPLE` → `-fcf-protection=full` | `-mbranch-protection=standard` | empty.
  `arch_flags TRIPLE` → previous output followed by ` $(hardening_flags T)` when non-empty.

- [ ] **Step 1: Failing tests** in `tests/unit/platform.test.sh`:

```bash
assert_eq "$(hardening_flags x86_64-unknown-linux-gnu)" "-fcf-protection=full"
assert_eq "$(hardening_flags x86_64-unknown-linux-musl)" "-fcf-protection=full"
assert_eq "$(hardening_flags aarch64-unknown-linux-gnu)" "-mbranch-protection=standard"
assert_eq "$(hardening_flags arm64-apple-darwin)" ""
assert_eq "$(hardening_flags wasm32-unknown-wasip1)" ""
assert_contains "$(arch_flags x86_64-unknown-linux-gnu)" "-fcf-protection=full"
assert_contains "$(arch_flags aarch64-unknown-linux-musl)" "-mbranch-protection=standard"
assert_eq "$(arch_flags arm64-apple-darwin)" ""
```

- [ ] **Step 2:** `tests/run.sh platform` fails on `hardening_flags: command not found`.
- [ ] **Step 3:** Implement. Then grep every `arch_flags` caller (stages 30, 31, 35, 60,
  `lib/sanitizers.sh`, `lib/flags.sh`) and confirm none is a musl **libc** compile: stage 35's
  `cflags`/`cflags_ldso` for the musl rebuild must not gain the flag (spec §4.1); strip it
  there with a local variable if `arch_flags` feeds them, and add a comment saying why.
- [ ] **Step 3b (amendment 1):** add `runtime_cet_cmake_args TRIPLE` (platform.sh):
  `-DLIBUNWIND_ENABLE_CET=ON -DCOMPILER_RT_ENABLE_CET=ON` on x86_64 Linux, empty elsewhere; pass
  it from stage 30's `runtimes_common_args` and `san_runtimes_base_args` (stages 31 and 60).
  Never `LIBUNWIND_ENABLE_GCS`. Unit tests: both options on x86_64 gnu/musl, none on aarch64
  and darwin, present in stage 30's and the variants' runtimes args.
- [ ] **Step 4:** `tests/run.sh` passes (fix any existing test that pinned the old
  `arch_flags` output).
- [ ] **Step 5:** Commit `build: compile runtimes with CET/BTI markers`.

### Task 2: CET in the component profile

**Files:**
- Modify (submodule, branch `cet-default`): `cflags/linux-amd64.txt`, `cflags/labs.disabled.txt`,
  and the submodule's own tests under `cflags/tests` if they pin the flag set
- Modify: gitlink `cflags`, `versions.env` (via `scripts/bump-submodules.sh`)
- Test: `tests/unit/flags.test.sh`

- [ ] **Step 1: Failing tests** in `tests/unit/flags.test.sh`:

```bash
assert_contains "$(target_cflags x86_64-unknown-linux-gnu)" "-fcf-protection=full"
assert_contains "$(target_cflags x86_64-unknown-linux-musl)" "-fcf-protection=full"
assert_contains "$(target_cflags aarch64-unknown-linux-gnu)" "-mbranch-protection=standard"
case "$(target_cflags arm64-apple-darwin)" in *cf-protection*) fail "darwin got CET" ;; esac
```

(use the file's existing assertion helpers for the negative case).
- [ ] **Step 2:** In `cflags/`: `git remote set-url origin https://github.com/elide-dev/cflags.git`
  is already done; create branch `cet-default`; move `-fcf-protection=full` and its comment
  from `labs.disabled.txt` to `linux-amd64.txt`, replacing the "CET ... remain opt-in" line
  with a comment that IBT/SHSTK instrumentation is on and enforcement depends on CPU, kernel,
  loader and every linked input. Run the submodule's tests. Commit there.
- [ ] **Step 3:** Bump the gitlink and pin with `scripts/bump-submodules.sh` (read it first;
  if it insists on a remote ref, set the gitlink with `git add cflags` and update the pin by
  hand to the same SHA). Run `scripts/check-versions.sh`.
- [ ] **Step 4:** `tests/run.sh` passes.
- [ ] **Step 5:** Commit `build: enable -fcf-protection=full for linux-amd64 components`. In
  the final report, state that the `cflags` branch is local and must be pushed and merged
  upstream before this branch's CI can fetch the gitlink.

### Task 3: Marker scan in stage 95

**Files:**
- Create: `scripts/verify/hardening.sh`
- Modify: `scripts/verify/checks.sh` (source it; call from `run_all_checks` for Linux triples,
  after `check_bitcode`), `tests/run.sh` only if new globs are needed
- Test: `tests/unit/hardening.test.sh` (new)

**Interfaces:**
- Produces:
  - `cf_marker_features CPU` → `IBT SHSTK` | `BTI PAC` | empty.
  - `cf_note_ok CPU NOTES_TEXT` → status 0 when the readelf `-n` text has a property line
    containing every feature for CPU.
  - `cf_bitcode_ok CPU LLVM_DIS_TEXT` (amendment 2) → status 0 when the module sets both flags
    (`cf-protection-branch`, `cf-protection-return` on x86_64; `branch-target-enforcement`,
    `sign-return-address` on aarch64) to a non-zero value. Pure bitcode is checked with it; a
    fat object must pass both it (on its `.llvm.lto` section) and `cf_note_ok`.
  - `cf_scan_exempt TRIPLE RELPATH GLIBC_LIST` → status 0 when the bundle-relative path is
    exempt (spec §4.3).
  - `check_cf_markers ROOT TRIPLE [VARIANT]` → `pass`/`fail` named `cf markers <T>`; with
    VARIANT, the add-on's real files only (used for cfi in Task 6).

- [ ] **Step 1: Failing tests:**

```bash
assert_eq "$(cf_marker_features x86_64)" "IBT SHSTK"
assert_eq "$(cf_marker_features aarch64)" "BTI PAC"
assert_eq "$(cf_marker_features wasm32)" ""
assert_ok   cf_note_ok x86_64 "    Properties:    x86 feature: IBT, SHSTK"
assert_fails cf_note_ok x86_64 "    Properties:    x86 feature: SHSTK"
assert_fails cf_note_ok x86_64 ""
assert_ok   cf_note_ok aarch64 "    Properties:    aarch64 feature: BTI, PAC"
assert_fails cf_note_ok aarch64 "    Properties:    aarch64 feature: PAC"
printf 'usr/lib/crt1.o\nusr/lib/libc_nonshared.a\n' > "$T/glibc.txt"
assert_ok   cf_scan_exempt x86_64-unknown-linux-gnu sysroot/x86_64-unknown-linux-gnu/usr/lib/crt1.o "$T/glibc.txt"
assert_fails cf_scan_exempt x86_64-unknown-linux-gnu sysroot/x86_64-unknown-linux-gnu/usr/lib/libz.a "$T/glibc.txt"
assert_ok   cf_scan_exempt x86_64-unknown-linux-musl sysroot/x86_64-unknown-linux-musl/usr/lib/libc.a /dev/null
assert_ok   cf_scan_exempt x86_64-unknown-linux-musl sysroot/x86_64-unknown-linux-musl/usr/lib/crt1.o /dev/null
assert_fails cf_scan_exempt x86_64-unknown-linux-musl sysroot/x86_64-unknown-linux-musl/usr/lib/libz.a /dev/null
assert_fails cf_scan_exempt x86_64-unknown-linux-gnu lib/clang/23/lib/x86_64-unknown-linux-gnu/libclang_rt.builtins.a "$T/glibc.txt"
```

  Check how `check_bitcode`/`check_glibc_floor` read `glibc-files.txt` and match its path
  format rather than the one guessed above; adjust the test to the real format.
- [ ] **Step 2:** `tests/run.sh hardening` fails.
- [ ] **Step 3:** Implement the three pure functions and `check_cf_markers`. Extract archive
  members per occurrence the way `check_bitcode` does; a non-ELF member passes; report at most
  five offenders plus the total. Use `readelf_bin` from `scripts/verify/elf.sh`.
- [ ] **Step 4:** `tests/run.sh` and `mise run lint` pass.
- [ ] **Step 5:** Commit `verify: fail on shipped objects without CET/BTI markers`.

### Task 4: `cfi` in the variant matrix and front-ends

**Files:**
- Modify: `versions.env` (`CFI_VARIANT_LIBCS="gnu musl"`), `scripts/lib/sanitizers.sh`
  (`triple_variants`, `all_variants`, new `triple_frontends`, `san_flag`, `render_san_cfg`,
  `render_san_wrapper`, `install_sanitizer_frontends`, `sanitizer_manifest_json`,
  `sanitizer_layer_flags`), `scripts/stages/60-sanitizer-addons.sh` (`remove_stale_addons`
  iterates the same list as `all_variants`), `scripts/gen-manifest.py` if it validates names
- Test: `tests/unit/sanitizers.test.sh`, `tests/unit/manifest.test.sh`

**Interfaces:**
- Produces: `variant_names` → `$SANITIZER_VARIANTS cfi` (single source for every loop that
  today iterates `$SANITIZER_VARIANTS`); `triple_frontends TRIPLE`; `san_flag cfi` → `cfi`;
  `san_is_cfi S` → status.

- [ ] **Step 1: Failing tests** (G/M as in the file; A=aarch64-unknown-linux-gnu):

```bash
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes triple_variants $G)" "asan tsan msan cfi"
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes triple_variants $M)" "cfi"
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes triple_variants $A)" ""
assert_eq "$(BUILD_SANITIZER_VARIANTS=no triple_variants $M)" ""
assert_eq "$(BUILD_SANITIZER_VARIANTS=yes all_variants)" "asan tsan msan cfi"
assert_eq "$(triple_frontends $G)" "asan lsan tsan msan ubsan cfi"
assert_eq "$(triple_frontends $M)" "ubsan cfi"
assert_eq "$(triple_frontends $A)" "asan lsan tsan msan ubsan hwasan"
assert_eq "$(triple_frontends arm64-apple-darwin)" "asan tsan ubsan"
assert_eq "$(triple_sanitizers $G)" "asan lsan tsan msan ubsan"   # unchanged: runtimes only
assert_eq "$(render_san_cfg $G cfi)" "-fsanitize=cfi
-flto=thin
-fvisibility=hidden
-fsanitize-cfi-icall-generalize-pointers"
assert_contains "$(render_san_wrapper $M cfi clang)" "cfi needs its add-on"
assert_contains "$(render_san_wrapper $M cfi clang)" "exit 2"
assert_contains "$(BUILD_SANITIZER_VARIANTS=yes addon_paths cfi)" "sysroot/$M+cfi"
assert_contains "$(BUILD_SANITIZER_VARIANTS=yes sanitizer_manifest_json)" '"cfi": "elide-toolchain-'
```

  Update the two existing assertions that pin `"asan tsan msan"`.
- [ ] **Step 2:** `tests/run.sh sanitizers` fails.
- [ ] **Step 3:** Implement. `render_san_cfg` for cfi emits exactly the four lines (no
  `-fno-omit-frame-pointer`). `sanitizer_layer_flags` for cfi adds `-fno-fat-lto-objects` and,
  when `src/cfi/<component>.ignorelist.txt` exists for `$CFI_COMPONENT`, a
  `-fsanitize-ignorelist=` for it (Task 5 exports `CFI_COMPONENT`). The manifest lists `cfi`
  under `addons`, never under `runtimes`.
- [ ] **Step 4:** `tests/run.sh` passes.
- [ ] **Step 5:** Commit `feat: add cfi to the add-on matrix and front-ends`.

### Task 5: Build the cfi add-on in stage 60

**Files:**
- Modify: `scripts/stages/60-sanitizer-addons.sh`, `scripts/lib/sanitizers.sh`
  (`component_variant_args`), `tests/stages/60-sanitizer-addons.check.sh`,
  `.github/workflows/job.build.yml` (comment/description text only: add-ons now include cfi
  and musl)
- Create: `src/cfi/README.md` (the exceptions policy from spec §4.4, and an empty list)
- Test: `tests/unit/sanitizers.test.sh`

**Interfaces:**
- Consumes: `san_is_cfi`, `variant_names`, `sanitizer_layer_flags`, `CFI_COMPONENT`.

- [ ] **Step 1: Failing tests:** a cfi run of the stage's pure helpers. Add
  `variant_uses_alloc_shim S` (status 1 for cfi, 0 otherwise) and assert both; assert
  `component_variant_args zlib` is empty under `SANITIZER_LAYER=cfi`.
- [ ] **Step 2:** Fails.
- [ ] **Step 3:** Implement in `stage_main`/helpers:
  - `build_variant_cxx`: for cfi, drop `-DLLVM_USE_SANITIZER` and append the four layer flags
    plus `-fno-fat-lto-objects` to `CMAKE_C_FLAGS`/`CMAKE_CXX_FLAGS`; musl triples already get
    `LIBCXX_HAS_MUSL_LIBC=ON` from `san_cxx_args`.
  - `build_variant_components`: export `CFI_COMPONENT="$c"` around each recipe call.
  - skip `build_mimalloc_shim` and `build_variant_elidealloc_shim` when
    `! variant_uses_alloc_shim "$s"`.
  - `assemble_variant_sysroot` already keeps base archives that were not rebuilt; confirm the
    `libmimalloc.a` special case does not create a dangling entry for cfi.
  - `tests/stages/60-sanitizer-addons.check.sh`: extend to the cfi layout.
- [ ] **Step 4:** `tests/run.sh` and `mise run lint` pass.
- [ ] **Step 5:** Commit `feat: build the cfi add-on (libc++ and components)`.

### Task 6: Verify the cfi add-on

**Files:**
- Create: `tests/fixtures/sanitizers/cfi-icall.c`, `tests/fixtures/sanitizers/cfi-vcall.cpp`
- Modify: `scripts/verify/sanitizers.sh` (`run_sanitizer_addon_checks`, `check_addon_layout`,
  new `check_cfi_canaries`), `tests/unit/sanitizers.test.sh`

**Interfaces:**
- Produces: `check_cfi_canaries ROOT TRIPLE` → three results: `cfi canary icall <T>`,
  `cfi canary vcall <T>`, `cfi negative control <T>`.

- [ ] **Step 1:** Fixtures. Both print `reached` to stdout and return 0 if the bad call
  returns. `cfi-icall.c`: take the address of `int f(int)`, launder it through a `volatile`
  `void *`, call it as `int (*)(double, double)`. `cfi-vcall.cpp`: two unrelated polymorphic
  classes `A` and `B`; `B *b = reinterpret_cast<B*>(static_cast<void*>(new A))` laundered
  through a `volatile` pointer, then `b->g()`. Neither may be undefined in a way that crashes
  without CFI on x86-64 (same argument registers unused by the callee; `A` and `B` each have
  one virtual at slot 0). Unit test: `assert_file` for both.
- [ ] **Step 2:** `run_sanitizer_addon_checks`: for cfi run `check_addon_archive`,
  `check_addon_layout`, `check_sqlite_authorizer`, `check_addon_clean`, `check_addon_cmake`,
  `check_addon_bitcode`, `check_cfi_canaries`; skip `check_sanitizer_trips`, mimalloc,
  elidealloc, env-runtime and Rust checks. Musl links pass `-static` as `check_smoke` does.
- [ ] **Step 3:** `check_addon_layout` for cfi: "instrumented" = `llvm-dis` of at least one
  member per archive contains `!type` metadata (grep `!type !`); no mimalloc expectations.
- [ ] **Step 4:** `check_cfi_canaries`: build each fixture with `<T>-cfi-clang[++] -O1`; run;
  pass when the exit status is 132 (SIGILL) and stdout lacks `reached`. Negative control:
  build both with plain `<T>-clang[++] -O1`, pass when both exit 0 and print `reached`.
  `check_addon_clean` already fails on non-zero exit; for cfi also treat status 132 as
  "CFI trap in <program>" in the failure text.
- [ ] **Step 5:** `tests/run.sh`, `mise run lint` pass. Commit
  `verify: clean workload and trap canaries for the cfi add-on`.

### Task 7: Helper CLI and GitHub Action

**Files:**
- Modify: `src/elide-toolchain` (POSIX sh: `san_flag`, `sanitizer_env`, `cmd_sanitizers`,
  usage text), `tests/unit/helper.test.sh`, `action/action.yml`, `action/lib.ts`,
  `action/lib.test.ts`, `action/dist/main.js` (rebuilt)

- [ ] **Step 1: Failing tests.** Helper: `env --target <musl> --sanitizer cfi` without the
  add-on exits non-zero naming `sanitizer-cfi`; with a fake add-on cfg + json it emits
  `ELIDE_SANITIZER=cfi`, no `ELIDE_SANITIZER_RUNTIME`, no `-Zsanitizer` Rust flags;
  `--static --sanitizer cfi` is accepted on musl; `--sanitizer cfi` on aarch64 and darwin
  targets is rejected as unsupported. Action: `cfi` is an accepted `sanitizer` value that
  requires the add-on on Linux (follow the msan cases in `lib.test.ts`).
- [ ] **Step 2:** Tests fail.
- [ ] **Step 3:** Implement; keep `src/elide-toolchain` POSIX (`shellcheck -s sh`).
- [ ] **Step 4:** Rebuild `action/dist/main.js` with the Bun version pinned in `mise.toml`
  using the build command in `action/package.json`. `mise run test` and `mise run lint` pass.
- [ ] **Step 3b (amendment 3):** `elide-toolchain check-cf [--require shstk|ibt|bti|pac]... FILE...`
  (spec §4.5): one line per file (`ok` / `MISSING <features>`), exit 0/1/2, default features by
  machine type (shstk+ibt on x86-64, bti+pac on aarch64). Unit-test argument handling and note
  parsing with canned readelf text in `tests/unit/helper.test.sh`; document it in
  `docs/reference.md`.
- [ ] **Step 5:** Commit `feat: select the cfi add-on from the helper and the action`.

### Task 8: Documentation

**Files:**
- Modify: `docs/reference.md` (new "Control-flow hardening" section; sanitizer matrix gains
  cfi), `docs/roadmap.md`, `README.md` (one line + link), `docs/ci.md` if it lists add-ons,
  `docs/openssf.md` only if it enumerates hardening evidence,
  `docs/superpowers/specs/2026-10-05-sanitizer-variants-design.md` §7.2 (replace the
  "out of scope" line with a pointer to the new spec)

- [ ] **Step 1:** Write the section per spec §4.6. Required statements, in these terms:
  markers and CFI traps are checked in CI; run-time CET/BTI enforcement is not verified;
  cfi add-on is x86-64 Linux, static archives, requires lld and `-flto=thin`, trap mode,
  generalized pointers. Amendment 4 replaces the earlier `-z shstk` advice: never recommend
  `-z shstk`/`-z force-ibt`; recommend `-z cet-report=error` as the qualification gate; say it
  fails today on glibc 2.17's `crt1.o`, `crti.o`, `crtn.o`, `libc_nonshared.a`; no shadow-stack
  claim on musl (components still get `endbr64`); Rust stable has no flag, nightly
  `-Zcf-protection=full` with `-Zbuild-std`. Roadmap: marked glibc-floor startup objects as the next
  planned work; hand-patched `endbr64` in musl libc as not planned.
- [ ] **Step 2:** `python3 scripts/source-notices.py`, `python3 scripts/ci-changes.py` as
  `AGENTS.md` describes, `mise run lint`, `mise run test`.
- [ ] **Step 3:** Commit `docs: control-flow hardening and the cfi add-on`.

## Completion report

List: commits made (both repositories), the checks run and their results, every place the
implementation departed from this plan and why, and the items only CI can confirm (marker
coverage per triple, libunwind with CET, DeduBB fixtures under the new default, CFI clean
runs per component, canary exit codes).
