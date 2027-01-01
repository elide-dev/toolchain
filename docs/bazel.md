# Bazel

`bzl/` is a Bazel module, `elide_toolchain`, that downloads the host's bundle and registers a
C/C++ toolchain for each of its triples. It needs Bazel 8 or newer with Bzlmod. Design:
[§4 of the Bazel design](superpowers/specs/2026-12-13-bazel-design.md).

## Use

The module is not on the Bazel Central Registry yet. Consume it from this repository:

```starlark
bazel_dep(name = "elide_toolchain", version = "2026.12.2")
git_override(
    module_name = "elide_toolchain",
    remote = "https://github.com/elide-dev/toolchain.git",
    commit = "<full commit SHA>",
    strip_prefix = "bzl",
)

toolchain = use_extension("@elide_toolchain//:extensions.bzl", "toolchain")
toolchain.bundle(version = "2026.12.2")
use_repo(toolchain, "elide_toolchain_bundles", "elide_toolchain_registrations")
register_toolchains("@elide_toolchain_registrations//:all")
```

`archive_override` with a source archive of the same commit and its `integrity` works too.

`toolchain.bundle(version, urls = [...], sha256 = {...})` selects one bundle (the root module's
choice wins; it may make only one).

- `sha256` is mandatory. For a release in `bzl/private/releases.bzl` it comes from there. For
  any other version (a mirror, an unreleased build, a release newer than your module commit)
  pass it per host: `sha256 = {"linux-amd64": "...", "linux-arm64": "...", "darwin-arm64": "..."}`,
  from the release's `<asset>.sha256`. A version with neither fails with
  `no sha256 for elide-toolchain <version> <platform>`: the rules never trust a first download.
- `urls` are templates tried in order, with `{version}` and `{asset}`
  (`elide-toolchain-<version>-<os>-<arch>.tar.xz`); a template without `{asset}` gets
  `/{asset}` appended. The default is GitHub Releases, then the R2 mirror
  `https://static.elideusercontent.com/toolchain/{version}/{asset}`, the same order as the action.

Registering via `@elide_toolchain_registrations` loads only platform constraints and
implementation labels. Bazel fetches the archive when it needs the selected C/C++
implementation or a direct bundle input. Some JVM builds also resolve a C++ toolchain.
The older `register_toolchains("@elide_toolchain_bundles//:all")` remains supported
and downloads the bundle during toolchain discovery.

The download is checksum-verified before extraction. A checksum shows the bytes are the
published ones; see [release verification](releases.md) to authenticate the publisher.

## Toolchains and platforms

Each bundle targets its own OS and architecture, so `@elide_toolchain_bundles//:all` holds:

| Host | Toolchains (one per triple) | Target platforms |
| --- | --- | --- |
| linux-amd64 | `x86_64-unknown-linux-gnu`, `x86_64-unknown-linux-musl` | `@elide_toolchain//platforms:linux_x86_64_gnu`, `:linux_x86_64_musl` |
| linux-arm64 | `aarch64-unknown-linux-gnu`, `aarch64-unknown-linux-musl` | `:linux_aarch64_gnu`, `:linux_aarch64_musl` |
| darwin-arm64 | `arm64-apple-darwin` | `:darwin_arm64` |

The constraint `@elide_toolchain//constraints:libc` (`:gnu`, `:musl`) separates the Linux
triples. Its default is `gnu`, so the host platform (which says nothing about libc) gets the gnu
toolchain. Select musl with `--platforms=@elide_toolchain//platforms:linux_x86_64_musl` or a
transition. Execution is always on the host: the bundle's tools run where they were built for.
Cross-OS and cross-architecture builds, and wasm32-wasip1 (no WASI sysroot ships), are out of
scope.

macOS uses the system SDK: the repository rule records `xcrun --show-sdk-path` at fetch time
and passes it as `SDKROOT`. Re-fetch (`bazel fetch --force @elide_toolchain_bundles//...`) after
changing Xcode.

## What the toolchain does

Compiles and links use the bundle's `<triple>-clang` (C) and `<triple>-clang++` (C++ and every
link), so its `<triple>.cfg` applies: target, sysroot, libc++, compiler-rt, libunwind, lld and
the deployment floors (glibc 2.17, macOS 11). Archives use `llvm-ar`, strip uses `llvm-strip`.
`-no-canonical-prefixes` and an execroot-relative `--sysroot` (Linux) keep paths relative, so
sandboxed and remote actions do not depend on where the bundle was extracted.

| Feature | Default | Effect |
| --- | --- | --- |
| `opt`, `dbg`, `fastbuild` | by `-c` | `opt`: `-O2 -DNDEBUG`, function/data sections, `--gc-sections` (macOS `-dead_strip`); `dbg`: `-g -O0` |
| `thin_lto` | off | Linux only: Bazel's distributed ThinLTO: `-flto=thin` compiles, an index-only link, a backend compile per object, then a native final link without `-flto` |
| `fat_lto_link` | off | `-Wl,--fat-lto-objects` on links: for links that are LTO only through bitcode inputs (Rust `-Clinker-plugin-lto`) |
| `static_link_cpp_runtimes` | on (Linux) | libc++, libc++abi and libunwind (static archives) are explicit link inputs |
| `fully_static_link` | on (musl) | `-static` on executables; disable with `features = ["-fully_static_link"]` |

ThinLTO and the bundle's fat-LTO archives: see [Bazel in the reference](reference.md#use). Index-only
links keep the archives' native code; in-process links (for example `-flto=thin` in `copts` and
`linkopts`) use their bitcode. `ld64.lld` has no index-only mode, so on macOS use
`copts`/`linkopts = ["-flto=thin"]` for an in-process ThinLTO link (darwin archives are pure
ThinLTO bitcode, and the bundle's clang and `ld64.lld` link them in process). The toolchain cannot
offer `thin_lto` there: Bazel turns that feature into an index-only link, so it is not defined
and Bazel ignores it.

Shared libraries of `cc_library` deps (a `cc_test` links them dynamically) are found through an
rpath relative to the binary: `$ORIGIN/...` on Linux, `@loader_path/...` on macOS, where each
dylib is also linked with the install name `@rpath/<solib name>` (ld64 would otherwise record
its `bazel-out` path) and `-headerpad_max_install_names`. musl links have no shared libraries.

Control-flow markers (CET on x86_64, BTI on aarch64) come from the bundle, not from the Bazel
rules: see [Control-flow hardening](reference.md#control-flow-hardening). Use
`--linkopt=-Wl,-z,cet-report=error` (or `-z bti-report=error`) to make a link fail on an unmarked
input.

## Not yet

- Sanitizer and cfi add-ons: a future `toolchain.addon(name = "asan")` will download the add-on
  and expose `<triple>-<sanitizer>` toolchains behind a `sanitizer` constraint. Until then, use
  the add-ons outside Bazel ([Sanitizers](reference.md#sanitizers)).
- Building this repository with Bazel (§5 and §6 of the design).
- Publication to the Bazel Central Registry.

## Maintenance

`bzl/private/releases.bzl` is generated: `python3 scripts/gen-bazel-releases.py --fetch` (needs
`gh`) records the `.sha256` asset of every published bundle, and
`python3 scripts/gen-bazel-releases.py DIR` records the `.sha256` files in `DIR`. Recorded hashes
are never replaced: a different hash for a known bundle is an error. The script also sets
`bzl/MODULE.bazel`'s version and the bundle `bzl/tests` exercises to the newest release;
`tests/test_gen_bazel_releases.py` checks that the three agree. A release cannot contain its own
hashes, so each release is followed by a reviewed pull request that runs the script.

`bzl/` does not change the bundle, so `scripts/ci-changes.py` treats it as a maintenance-only
path: a change under `bzl/` alone runs the fast checks and the Bazel job, not the native build.

## Tests

`bzl/tests` is a consumer workspace (`local_path_override` of `..`) with Bazel pinned in
`.bazelversion`. `bazel test //...` there builds hello-world C and C++ (plain and ThinLTO) for every
triple of the host bundle and runs `check.sh`, which:

- runs each binary;
- checks that a ThinLTO compile emits LLVM bitcode (raw, or the wrapper clang emits for
  Darwin targets);
- checks that an object compiled with `-fcf-protection=full` (x86_64) or
  `-mbranch-protection=standard` (aarch64) carries the note, so the next check cannot pass
  vacuously;
- reads each Linux binary's note with `llvm-readelf -n`. The binaries are compiled with that
  flag, as a consumer who wants the marker would (the bundle adds none to user code). A missing
  note fails the gnu test when the bundle's own `sysroot/<triple>/usr/lib/Scrt1.o` carries the
  note (marked startup objects, #78); otherwise, and on musl, it is reported, not required:
  musl libc and its startup objects are unmarked.

The `job.bazel-rules.yml` CI job runs it on GitHub-hosted linux-amd64 and linux-arm64 runners and,
for maintainer-reviewed code only, on the darwin pool. Pull requests and the merge queue run it
when `scripts/ci-changes.py` selects it (`bzl/`, the job's workflow, the releases generator and
its test); every main push runs it. Locally:

```sh
cd bzl/tests && bazelisk test //...
```

The first run downloads and extracts one bundle (about 1 GB). `thin_lto_link_test` (an
analysis test) checks the action arguments: `-flto=thin` and `thinlto-index-only` on the
index-only link, neither `-flto=thin` nor a fat-LTO option on the final native link. `linux_rpath_test`, `darwin_rpath_test` and `darwin_install_name_test` check the
runtime search path and install name arguments on the link actions; each runs on its own host OS
only. The note parser (`bzl/tests/cf_note.sh`) has a unit test,
`tests/unit/bzl-cf-note.test.sh`, that covers the readelf spellings.

`bzl/tests/MODULE.bazel.lock` is committed: it records the hash of every Bazel Central
Registry file the test workspace resolves, and Bazel refuses a registry file that does not
match. Commit the lockfile changes that a dependency bump produces.
