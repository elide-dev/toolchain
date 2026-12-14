# Bazel: consumer rules (#84) and a hermetic, cached build (#83)

Date: 2026-12-13. Status: §4 (#84, consumer rules) approved for implementation; §5-§6 (#83,
building this repository with Bazel) deferred by Sam on 2026-12-13 and kept as the record of
the chosen hybrid approach. BuildBuddy is the cloud-hosted service, used from our own
runners. Issues: elide-dev/toolchain#84, #83.

## 1. Intent

CI for this repository is slow and painful: a push to `main` takes two to three hours on the
self-hosted pools, and a change to one component rebuilds or re-verifies far more than it
touches. We want to build this repository, to the extent possible, with hermetic Bazel so that
BuildBuddy's remote cache serves every action whose inputs did not change. Separately,
consumers who build with Bazel need first-class rules that fetch a bundle and register it as
their C/C++ toolchain, replacing the hand-wiring described in `docs/reference.md#bazel`.

The two share one piece: the cc toolchain definition for a bundle. The consumer rules (#84)
register it over a downloaded release; the in-repo build (#83) registers the same definition
over the bundle tree it has just built, to compile components.

### Goals

1. A Bazel module in `bzl/` (module name `elide_toolchain`) that downloads a released bundle,
   verifies its SHA-256, and registers a `cc_toolchain` per bundle triple, with platforms and
   constraints that select gnu vs musl.
2. A root `MODULE.bazel` that builds the same bundle `build.sh` builds, for linux-amd64,
   linux-arm64 and darwin-arm64, and whose actions are cacheable in BuildBuddy.
3. A CI change after which a component-only change does not rebuild LLVM, runtimes or sysroots,
   and an unchanged fixture's verification result comes from the cache.
4. Parity: the Bazel bundle and the `build.sh` bundle have the same file list, the same
   `manifest.json` (modulo build timestamps and revision), and both pass stage 95's checks.

### Non-goals

- Remote execution (RBE). Remote cache only; execution stays on the existing `*-cipool`
  runners. Moving execution off our runners changes who runs our builds and is its own decision.
- Rewriting LLVM's build in Bazel (upstream's `utils/bazel` overlay). LLVM stays CMake.
- Bit-for-bit reproducibility of the bundle.
- Cosmo (#81) and Safe C (#82); Windows; cross-OS or cross-arch bundles.
- Rust toolchain registration for `rules_rust` (possible follow-up; the bundle ships `rust/`).

### Anti-goals

- A release whose bits came from a shared writable cache.
- Weakening cache correctness to raise hit rates (e.g. dropping inputs from action keys,
  relaxing ccache or PCH validation, `--noexperimental_check_output_files`-style shortcuts).
- Two build systems that drift: Bazel and `build.sh` must agree until one is retired.

## 2. Constraints (from AGENTS.md, docs/ci.md, docs/building.md)

- Downloads are checksum-verified before use: every `http_archive`/`http_file` carries
  `sha256`/`integrity`, sourced from `versions.env` (single source of truth).
- Cache keys account for implicit compiler configuration. Under Bazel this means the
  compiler, sysroot and flags are declared inputs of every action; no action reads
  `/usr/bin/cc`, host headers or host libraries undeclared (macOS: Xcode SDK, see §5.4).
- Review, main and release cache scopes stay separate. `docs/ci.md` currently says "No shared
  writable remote cache ... is introduced"; this design changes that policy (§6) and must
  update `docs/ci.md`, `SECURITY.md` and `docs/openssf.md` in the same PR.
- Fork code never runs on the self-hosted pool, and fork PRs never receive cache credentials.
- Preserve: glibc 2.17 / macOS 11 floors, host ISA, relocatable paths, libc++ linkage, Linux
  fat ThinLTO archives, Rust bitcode compatibility with the pinned LLVM, CET/BTI markers.
- Stage stamps are not build evidence; Bazel's action cache replaces them for CI.
- No heavy local builds on the maintainer's machine: verification happens in CI.

## 3. Approaches considered

1. **One Bazel action per `build.sh` stage.** Fast to stand up, scripts unchanged, caching at
   stage granularity. Not hermetic inside big stages; a stage-2 LLVM miss is a ~1 h action.
2. **Fully native Bazel** (LLVM via `utils/bazel`, components via BUILD files, sysroots via
   repository rules). Finest caching and RBE-ready, but the overlay does not cover our patched
   CMake configuration, BOLT, fat-ThinLTO runtimes or the glibc-sysroot stage-2 link. A second
   LLVM build to maintain; months of work and permanent drift.
3. **Hybrid (chosen by Sam, 2026-12-13).** Hermetic inputs and tools declared in Bazel; cheap,
   high-churn work (components, mimalloc/shim, sysroot assembly, packaging, verification
   fixtures) as fine-grained native Bazel targets; LLVM stage 2 and the LLVM runtimes as coarse
   CMake actions keyed on exactly their inputs, split later only if measurements say so.

## 4. #84: consumer rules (`bzl/`)

### 4.1 Shape

```
bzl/
  MODULE.bazel            module(name = "elide_toolchain"), deps: rules_cc, platforms, bazel_skylib
  BUILD.bazel
  extensions.bzl          module extension `toolchain`
  private/
    releases.bzl          generated: version -> {asset -> sha256} for every published bundle
    repo.bzl              repository rule: download + verify + extract one bundle
    cc_toolchain_config.bzl   one cc_toolchain_config per triple (shared with §5)
  constraints/BUILD.bazel     constraint_setting `libc` with values `gnu`, `musl`
  platforms/BUILD.bazel       e.g. :linux_x86_64_gnu, :linux_x86_64_musl, :darwin_arm64
  tests/                  example workspace exercised in CI (§4.4)
```

Consumer usage:

```starlark
bazel_dep(name = "elide_toolchain", version = "2026.12.2")
toolchain = use_extension("@elide_toolchain//:extensions.bzl", "toolchain")
toolchain.bundle(version = "2026.12.2")          # sha256 from releases.bzl
# or: toolchain.bundle(version = ..., urls = [...], sha256 = {...}) for mirrors/unreleased
use_repo(toolchain, "elide_toolchain_bundles")
register_toolchains("@elide_toolchain_bundles//:all")
```

### 4.2 Behaviour

- Downloads the host's bundle from GitHub Releases, falling back to the R2 mirror
  (`https://static.elideusercontent.com/toolchain/<version>/`), as the Action does. SHA-256 is
  mandatory; an unknown version without explicit hashes is an error, not a TOFU download.
- `releases.bzl` is regenerated from the published `.sha256` assets by a checked-in script.
  A tag cannot contain its own bundles' hashes, so after publication the release workflow's
  publication job opens a reviewed follow-up PR with the update (builder's call). Until it
  merges, consumers pass `sha256` explicitly. The module version equals the toolchain
  version it was released with; `releases.bzl` covers every earlier release.
- One `cc_toolchain` per bundle triple, using the bundle's `<triple>-clang`/`-clang++` (its
  `.cfg` carries sysroot, libc++, floors, CET/BTI flags), `ld.lld`, `llvm-ar`, etc. Features:
  `thin_lto` (index-only links behave per `docs/reference.md#bazel`), `fat_lto_link`
  (`-Wl,--fat-lto-objects` for Rust-bitcode-only links), `opt`/`dbg`/`fastbuild`, static
  linking of libc++. Sanitizer and cfi add-ons: optional `toolchain.addon(name = "asan")`
  downloads the add-on and exposes `<triple>-asan` toolchains behind a `sanitizer` constraint.
- Exec platform = target platform's OS/arch (the bundle is host-native). wasm32-wasip1 is
  out of scope for v1 (needs an external WASI sysroot).

### 4.3 Distribution

The module lives in this repository and is consumed with `git_override`/`archive_override`
until we publish it. Publishing to the Bazel Central Registry (or an Elide registry) is a
follow-up once the API has a consumer (Elide).

### 4.4 Verification

A CI job on GitHub-hosted runners (no native build needed) runs `bazel test` in
`bzl/tests/` against the latest release for linux-amd64 and on the darwin pool for
darwin-arm64: C and C++ binaries for gnu and musl, a `thin_lto` link, an index-only
(distributed ThinLTO) link checked with `bazel aquery`, and a `-z cet-report=error` link once
#78 lands. linux-arm64 runs on its pool.

## 5. #83: building this repository with Bazel

### 5.1 Layout

Root `MODULE.bazel` (module `elide_toolchain_build`, `local_path_override` on `bzl/`). One
Bazel package per concern: `//sources`, `//sysroot/gnu`, `//sysroot/musl`, `//llvm`,
`//runtimes`, `//components/<name>`, `//alloc`, `//package`, `//verify`. Shell libraries in
`scripts/lib/` stay the source of the flag logic; Bazel calls them rather than duplicating
flags in Starlark where a stage is wrapped.

### 5.2 Hermetic inputs

- Submodule sources: the gitlinks are the pins. Bazel reads them as `local_repository`/
  filegroups of the checked-out submodule trees, with `src/patches/<component>/` applied
  inside the action (never in the submodule checkout).
- Downloads in `versions.env` (stage-1 LLVM, glibc RPMs, kernel headers, Rust, ICU) become
  `http_archive`/`http_file` with the same SHA-256. A small generator turns `versions.env`
  into a `.bzl` file; a unit test fails when the two disagree.
- Build tools: CMake, Ninja, Python, rsync, xz, bison/gawk where still needed, as pinned
  hermetic toolchains or checksummed downloads. The host provides only the kernel, a shell,
  coreutils and (macOS) Xcode.
- Host identity (builder's call): Linux actions still load the runner's glibc and libstdc++
  through the prebuilt LLVM, CMake and Python. Rather than containerising every action now, a
  repository rule records the host image identity (`/etc/os-release`, glibc version, libstdc++
  hash) and it is an input to every action key, as Xcode is on darwin (§5.4). Running actions
  in a digest-pinned container is a later hardening step.
- Stage-1 compiler: unchanged, the pinned official LLVM 23 release (`STAGE1_SOURCE=prebuilt`),
  registered as the exec toolchain for sysroot and runtime actions. The previous Elide release
  is not used as a bootstrap compiler.

### 5.3 Granularity

| Work | Bazel form | Why |
|---|---|---|
| glibc RPM extraction, kernel headers, musl phase 1/2 | native rules / small genrules | cheap, deterministic, many dependents |
| compiler-rt + libunwind/libc++abi/libc++ per triple; sanitizer runtimes | one CMake action per triple (rules_foreign_cc style or a custom rule) | upstream CMake is authoritative |
| LLVM stage 2 (+ BOLT/Polly), propeller | one CMake action per host | ~1 h; split only if measurements justify it |
| components (zstd, zlib-ng, aws-lc, ...) | native `cc_library`/CMake actions per component per triple, compiled with the §4 toolchain config over the just-built tree | high churn; cache per component |
| mimalloc, elidealloc-shim | native targets | small, first-party |
| sanitizer/cfi add-ons | per (sanitizer, component) actions | currently the slowest part of main pushes |
| package (cfgs, CMake files, manifest, SBOM, tarball) | native rules | deterministic output |
| verify fixtures | `sh_test`/`cc_test` per fixture, cached | unchanged inputs give cached passes |

Fixtures depend only on the files they use (clang, the triple's cfg, one sysroot, ...) taken
from an *unstamped* bundle tree. Stamping (git revision in `manifest.json`, SBOM timestamp)
happens only in the packaging action, so an unrelated commit does not invalidate every fixture.
Evidence is not weakened: every main push and every release still runs the full stage-95 suite,
uncached, against a fresh extraction of the stamped archive (builder's call, 2026-12-13).

Accepted invalidation (builder's call): zstd and zlib-ng feed the stage-2 LLVM (stage 36), so a
bump of either rebuilds LLVM; a change to `cflags`/`cflags.local` or the CET/BTI defaults
rebuilds everything downstream. Both are correct under content addressing and rare.

Uncacheable checks are tagged `no-remote-cache`/`external`: Docker container compatibility
checks, live Propeller (LBR/SPE) probes, anything reading host CPU state.

### 5.4 macOS

darwin keeps today's shape: stage 10 builds the shipped LLVM with Xcode's clang (there is no
darwin prebuilt pin). darwin builds against Xcode's SDK. The SDK path and Xcode version are inputs to every darwin
action key (via a repository rule that records `xcodebuild -version` and the SDK path), so a
runner Xcode upgrade invalidates the cache instead of silently mixing SDKs.

### 5.5 Parity and migration

1. Phase A: wrap every stage as a coarse Bazel action (approach 1) to get an end-to-end Bazel
   bundle quickly. The Bazel build and parity job (file list, manifest, stage 95 on the Bazel
   bundle) run nightly and on demand, linux-amd64 first, not on every push, so the pools do not
   carry two full builds per main push (builder's call).
2. Phase B: replace wrapped stages with the fine-grained forms in §5.3, highest churn first
   (components and add-ons, then verify, then sysroots and packaging).
3. Phase C: PR and main CI build with Bazel only; `build.sh` stays for local use and as the
   release path until two consecutive releases built by Bazel pass parity, then releases move.
   Retiring `build.sh` is a separate decision.

## 6. Cache trust model

BuildBuddy's cache is content-addressed, but whoever can write the action cache can claim any
output for an action key, so write access is a trust boundary.

- **main scope:** push-to-`main` builds use a read-write API key stored in a protected GitHub
  environment available only to `on.push.yml` on `main`.
- **review scope:** same-repository PR and merge-queue builds use a read-only key for the main
  scope (`--remote_upload_local_results=false`) plus a per-PR local `--disk_cache` on the
  runner under the existing `$HOME/.cache/elide-toolchain/v2/review-<n>/` path. PR results
  never enter the shared cache. Fork PRs and Dependabot get no key (they already skip native).
- **release scope:** release builds run without remote cache reads or writes, from clean,
  as today. A release never consumes bits it did not build.
- Instance names (`--remote_instance_name=elide-toolchain/<scope>/<os>-<arch>`) separate
  namespaces but are not an authorization boundary; keys are.

## 7. Left to the builder

- Choice between `rules_foreign_cc` and a small custom CMake rule for the coarse actions.
- Exact hermetic tool sources (BCR modules vs checksummed upstream binaries).
- Whether ccache is allowed inside the coarse LLVM action as a miss mitigation (content-
  validated, outside the sandbox via `--sandbox_writable_path`) or dropped.
- BuildBuddy org/key provisioning steps (documented, performed by an admin).
