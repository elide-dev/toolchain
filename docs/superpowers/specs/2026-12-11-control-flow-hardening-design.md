# Control-Flow Hardening: Design

Date: 2026-12-11. Status: approved in conversation; implementation plan in
`docs/superpowers/plans/2026-12-11-control-flow-hardening.md`.

## 1. Intent

Consumers of the bundle's static libraries should be able to turn on hardware control-flow
protection (CET on x86-64, BTI/PAC on arm64) and Clang CFI without rebuilding our libraries.
The hardware schemes are backward compatible, so they belong in the one default build. CFI
changes how code is compiled and linked, so it ships as an add-on, like the sanitizer variants.

### Goals

1. Every Linux object this project compiles carries the control-flow marker note for its CPU:
   `IBT, SHSTK` on x86-64, `BTI, PAC` on aarch64 (`BTI` alone for hand-written assembly that
   does not sign its return address; the scan requires `BTI` in the note and PAC in bitcode).
2. Stage 95 fails when a shipped object we built lacks the marker.
3. A `cfi` add-on archive for x86-64 Linux (gnu and musl) holding libc++ and every enabled
   component compiled with Clang CFI, selected through `<T>-cfi-clang` wrappers.
4. Documentation that states exactly what is verified and what is not.

### Non-goals

- arm64e, ShadowCallStack (`-ffixed-x18`), Arm GCS, cross-DSO CFI, kernel CFI.
- CFI for Rust, darwin or aarch64.
- Marking musl libc itself or glibc's prebuilt files; replacing glibc's startup objects.
- Any claim that CET or BTI is enforced at run time. CI hosts do not provide it.

### Anti-goals

- A marker forced by the linker onto code that was not compiled for it.
- A CFI add-on that passes only because checks were disabled wholesale.

## 2. Findings that shape the design (2026-12-11)

Measured with `llvm-readelf -n` on `out/g217-linux-amd64` (glibc 2.17 sysroot):

| Object | ELF objects | With x86 feature note |
|---|---|---|
| glibc `crt1.o`, `crti.o`, `crtn.o` (CentOS 7, 2.17) | 1 each | 0 |
| `libz.a` / `libcrypto.a` / `libzstd.a` | 52 / 374 / 38 | 0 |
| `libc++.a`, `libunwind.a`, `libclang_rt.builtins.a`, `clang_rt.crtbegin.o`, `libmimalloc.a` | 81, 9, 173, 1, 22 | 0 |
| musl `crt1.o`, `crti.o`, `crtn.o` | 1 each | 0 |

Consequences:

- The cflags profile reaches components only. Runtimes, builtins, sanitizer runtimes and
  mimalloc take `arch_flags` (`scripts/lib/platform.sh`), so they need the flag separately.
- The linker keeps a marker only if every input has it. glibc's 2.17 startup objects never
  will, so a link against the bundled gnu sysroot yields an unmarked output. (`-z shstk` would
  force the mark regardless of inputs; per amendment 4 it is never passed or recommended, see
  §4.6.) A link-time `-z cet-report=error` gate on our own fixtures would therefore always fail;
  the check has to scan our own objects instead.
- `cflags/` is the `elide-dev/cflags` submodule; `-fcf-protection=full` currently sits in its
  `labs.disabled.txt`. Linux arm64 already has `-mbranch-protection=standard` there.

## 3. Approaches

**CET flag placement.** (a) Move the flag into `cflags/linux-amd64.txt` upstream and bump the
gitlink. (b) Add `cflags.local/linux-amd64.txt`. Chosen: (a), so the shared profile and this
bundle do not diverge. Cost: a PR to `elide-dev/cflags` must merge before this repository's
gitlink bump can pass CI.

**Coverage check.** (a) Link fixtures with `-z cet-report=error` / `-z bti-report=error`.
(b) Scan shipped objects with `llvm-readelf -n`. Chosen: (b); (a) cannot pass with glibc 2.17
startup objects and only sees objects a fixture happens to pull in.

**CFI delivery.** (a) A fourth add-on through the existing stage-60 machinery. (b) A separate
full bundle. (c) CFI in the default libraries. Chosen: (a). (b) repeats ~590 MiB for a few MiB
of distinct content. (c) forces LTO, hidden visibility and one type-check scheme on everyone.

## 4. Design

### 4.1 Hardening flags for toolchain-layer builds

New `hardening_flags TRIPLE` in `scripts/lib/platform.sh`:

| Triple | Output |
|---|---|
| `x86_64-*-linux-*` | `-fcf-protection=full` |
| `aarch64-*-linux-*` | `-mbranch-protection=standard` |
| anything else | empty |

`arch_flags` appends it, so stages 30, 31, 35 and 60 pick it up without further edits. musl
libc (stage 21, and the musl build inside stage 35) is deliberately left alone: its assembly
has no landing pads and its loader never enables the features.

The flag alone does not make the runtimes shadow-stack aware. libunwind compiles its
shadow-stack unwinding only when both `__CET__` and `__SHSTK__` are defined
(`libunwind/src/shadow_stack_unwind.h`), which its `LIBUNWIND_ENABLE_CET` option provides
(`-fcf-protection=full -mshstk`). `COMPILER_RT_ENABLE_CET` marks compiler-rt's builtins and crt
objects. New `runtime_cet_cmake_args TRIPLE` (`scripts/lib/platform.sh`) emits
`-DLIBUNWIND_ENABLE_CET=ON -DCOMPILER_RT_ENABLE_CET=ON` for x86_64 Linux and nothing elsewhere;
stage 30's `runtimes_common_args` and the stage-31/60 `san_runtimes_base_args` pass it, so the
stage-60 variant libc++ build (which builds libunwind but never ships it) matches stage 30.
`LIBUNWIND_ENABLE_GCS` stays off (Arm GCS is a non-goal).

### 4.2 Component flags

`elide-dev/cflags`: move `-fcf-protection=full` from `labs.disabled.txt` to `linux-amd64.txt`
and reword the "remain opt-in" comment. This repository bumps the `cflags` gitlink and the
generated pin in `versions.env` (`scripts/bump-submodules.sh`).

### 4.3 Marker scan (stage 95)

New `scripts/verify/hardening.sh`, sourced by `checks.sh`; `check_cf_markers ROOT TRIPLE` runs
per Linux triple from `run_all_checks`.

- Scanned: every `.o` and every archive member under `sysroot/<T>/usr/lib`, `lib/<T>` and
  `lib/clang/<major>/lib/<T>`.
- A native ELF member passes when its `.note.gnu.property` lists both features for the CPU.
- Bitcode must carry the mark too: an LTO link drops the note if any merged module lacks the
  module flags the code generator turns into it (`X86AsmPrinter` emits IBT/SHSTK from
  `cf-protection-branch`/`cf-protection-return`; AArch64 BTI/PAC from
  `branch-target-enforcement`/`sign-return-address`). A member with bitcode (pure bitcode, or
  the `.llvm.lto` section of a fat object) must set both flags to a non-zero value in its
  `llvm-dis` output; a fat object must pass both the note check and the bitcode check.
- The same scan runs over the cfi add-on's real files (`sysroot/<T>+cfi/usr/lib`,
  `lib/<T>/cfi`), whose archives are pure bitcode, as `check_cf_markers ROOT T cfi`.
- Exempt: paths in `glibc-files.txt` (gnu); musl libc's own files (`libc.a`, `crt1.o`,
  `Scrt1.o`, `rcrt1.o`, `crti.o`, `crtn.o` and the stub archives) on musl; nothing else.
- On musl the scan is still run for components and runtimes, so they stay marked.
- Failure output names up to five offending `archive(member)` pairs and the count.

### 4.4 CFI add-on

Name `cfi`; asset `elide-toolchain-<ver>-linux-<arch>-sanitizer-cfi.tar.xz`, so the add-on
tooling (helper, action, manifest, stage 90) needs no new asset scheme.

**Matrix.** `versions.env` gains `CFI_VARIANT_LIBCS="gnu musl"`. `triple_variants T` appends
`cfi` when the existing variant gates hold (`BUILD_SANITIZERS`, `BUILD_SANITIZER_VARIANTS`,
`SANITIZER_VARIANT_CPUS`) and `T`'s libc is listed. `all_variants` iterates
`$SANITIZER_VARIANTS cfi`. `triple_frontends T` = `triple_sanitizers T` plus `cfi` where the
CPU and libc qualify (independent of whether add-ons are being built), and
`install_sanitizer_frontends` iterates it.

**Layer cfg** (`<T>-cfi.cfg`), trap mode, no runtime:

```
-fsanitize=cfi
-flto=thin
-fvisibility=hidden
-fsanitize-cfi-icall-generalize-pointers
```

`-fsanitize-cfi-icall-generalize-pointers` must match across every translation unit, so it is
part of the layer, not a per-component setting. musl links stay `-static` as today.

**Wrapper.** Without the add-on, `<T>-cfi-clang` fails like msan's wrapper does: an
uninstrumented libc++ fails virtual-call checks.

**Contents.** `lib/<T>/cfi/{libc++,libc++abi,libc++experimental}.a`; the farm `sysroot/<T>+cfi`
with every enabled component rebuilt under the layer; `<T>-cfi.addon.cfg`; `cfi.addon.json`.
All archives are pure ThinLTO bitcode (`-fno-fat-lto-objects`). No mimalloc or elidealloc
shim: the farm keeps the base archives, because CFI does not replace the allocator. libunwind
is never shipped in a variant.

**libc++.** `LLVM_USE_SANITIZER` has no CFI value, so the cfi variant passes the layer flags
through `CMAKE_C_FLAGS`/`CMAKE_CXX_FLAGS` and omits `LLVM_USE_SANITIZER`.

**Component exceptions.** Order of preference when a component trips a check in CI:
(1) nothing; (2) a `fun:`/`src:` entry in `src/cfi/<component>.ignorelist.txt`, passed with
`-fsanitize-ignorelist=` for that component only; (3) `-fno-sanitize=cfi-icall` for that
component, recorded in docs. Disabling all of CFI for a component is not allowed; the
component is dropped from the add-on and listed as unsupported instead.

**Verification** (`run_sanitizer_addon_checks`, cfi branch):

- archive and layout checks as for other add-ons; "instrumented" means each real farm archive
  and each variant libc++ archive has at least one member whose bitcode carries CFI type
  metadata;
- clean: `clean.cpp`, `workload.c` over every enabled component, run to completion;
- canaries, each must die with SIGILL: `cfi-icall.c` (call through a pointer of the wrong
  function type) and `cfi-vcall.cpp` (virtual call on an object of an unrelated class);
- negative control: the same canaries built with the plain `<T>-clang` exit 0;
- skipped for cfi: mimalloc, elidealloc, Rust and `ELIDE_SANITIZER_RUNTIME` checks.

**Selection.** `src/elide-toolchain` (`--sanitizer cfi`, `sanitizers`, `addon install
sanitizer-cfi`), `action/` (`sanitizer: cfi`, rebuilt `dist/main.js`), manifest `sanitizers`
and `addons` sections.

### 4.5 Consumer verifier

`elide-toolchain check-cf [--require shstk|ibt|bti|pac]... FILE...` (POSIX sh, in
`src/elide-toolchain`) lets consumers gate their own outputs. For each ELF file it reads the GNU
property note with the bundle's own `llvm-readelf` and prints `FILE: ok` or
`FILE: MISSING <features>`. The default requirement follows the machine type: `shstk ibt` on
x86-64, `bti` on aarch64; `--require` replaces it. Exit 0 only when every file has every
required feature, 1 when one is missing, 2 on usage errors or non-ELF input. It checks the
marker only, never enforcement. Documented in `docs/reference.md`.

### 4.6 Documentation

`docs/reference.md` gains "Control-flow hardening": what is compiled in per triple; CFI add-on
usage and its exceptions list; `check-cf`. It states that markers and CFI traps are verified in
CI and that run-time CET and BTI enforcement is not. On consumers' own outputs (amendment 4) it
says:

- lld's `-z cet-report=error` (aarch64: `-z bti-report=error`) is the recommended qualification
  gate, and it names unmarked inputs;
- with the bundled gnu sysroot that gate currently fails on glibc 2.17's startup objects
  (`crt1.o`, `crti.o`, `crtn.o`, `libc_nonshared.a`), so outputs linked against that sysroot are
  unmarked today; marked startup objects are an open follow-up;
- `-z shstk` / `-z force-ibt` force the mark regardless of inputs, making the binary claim a
  protection its inputs may not have; the toolchain never passes them and consumers should not
  use them as a default;
- the toolchain claims no shadow-stack support on musl targets (musl's `setjmp`/`longjmp` and
  loader are not shadow-stack aware), though musl-target components are still compiled with
  `endbr64` landing pads;
- Rust: stable has no cf-protection flag; on nightly, `-Zcf-protection=full` with `-Zbuild-std`;
  without that, Rust objects drop the mark.

`docs/roadmap.md` records marked glibc-floor startup objects as the next planned piece of work,
and arm64e, GCS, aarch64 CFI and hand-patched `endbr64` in musl libc as not planned.

## 5. Risks

- `-fcf-protection=full` alone does not enable libunwind's shadow-stack unwinding: it needs
  `__CET__` and `__SHSTK__`, which `LIBUNWIND_ENABLE_CET=ON` supplies (§4.1). With it, libunwind
  compiles in the shadow-stack pop path (`incssp`, a no-op where shadow stacks are off). The
  existing C++ smoke and exception fixtures must still pass on CI hosts without CET.
- OpenSSL and sqlite function-pointer casts may trip `cfi-icall` even with generalized
  pointers (§4.4 exceptions).
- The DeduBB patch reads the `cf-protection-branch` module flag; its fixtures run with the new
  default and may need updated expectations.
- Hand-written assembly in a component may lack the marker; the scan will name it. Fix with
  the component's own CET option or a maintained patch in `src/patches/`, never an exemption.
- Nothing here is built locally. Every claim above is confirmed only when CI passes.

## 6. Left to the builder

Exact fixture source, readelf parsing, and which components need ignorelist entries (decided
by CI results, within §4.4's order of preference).
