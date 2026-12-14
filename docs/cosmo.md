# Cosmopolitan add-on

[Cosmopolitan Libc](https://github.com/jart/cosmopolitan) builds Actually Portable Executables
(APE): one file that runs on Linux, macOS, Windows and the BSDs, on x86_64 and aarch64. The `cosmo`
add-on ships cosmocc 5.1.0 with one change that matters: `cosmocc -mclang` compiles with exactly the
bundle's own clang (issue #81), so Cosmopolitan code sees the same compiler as the rest of the
toolchain.

## Install

The add-on is a separate release asset for every bundle platform,
`elide-toolchain-<ver>-<os>-<arch>-cosmo.tar.xz` (+ `.sha256`). It must come from the same release
as the bundle, because the front-ends refuse any other version.

```sh
elide-toolchain addon install cosmo         # GitHub release, then the R2 mirror; checksum and version checked
```

```yaml
- uses: elide-dev/toolchain/action@<sha>
  with:
    addon: cosmo
```

## Use

```sh
cosmocc -mclang -O2 -o hello hello.c        # compiled by the bundle's clang, linked by GNU ld
cosmoc++ -mclang -O2 -o hello hello.cpp
cosmocc -O2 -o hello hello.c                # upstream's default: GCC 16.2
./hello                                      # an APE; hello.com.dbg / hello.aarch64.elf are the ELF halves
```

- **Compiling:** `-mclang` (upstream-experimental) compiles every translation unit twice, with
  `--target=x86_64` and `--target=aarch64`, through `libexec/cosmocc/libexec/clang`. That file is
  a wrapper that runs the bundle's `bin/clang --no-default-config`. Neither the bundle's
  `<triple>.cfg` nor any other clang config reaches a Cosmopolitan compile. cosmocc supplies its
  own headers, flags and libraries.
- **Linking:** links always use cosmocc's GCC driver and GNU ld.bfd with Cosmopolitan's linker
  scripts. lld is not supported upstream (jart/cosmopolitan#180).
- **One-step builds:** upstream 5.1.0 silently compiles with GCC whenever the same call also links
  (`cosmocc -mclang -o prog prog.c`). The add-on carries `src/patches/cosmocc/` so that `-mclang`
  compiles with clang in every mode.
- **One-step `-mclang` links through GCC.** In `cosmocc -mclang -o prog prog.c` every flag reaches
  both the clang compile and the GCC link driver. Clang-only flags such as `-flto`, `-mllvm …` or
  `-fsanitize=…` therefore break or are misread at the link. Compile with `-c` and link separately
  without them, or avoid them: LTO and sanitizers are not supported with Cosmopolitan here.
- **Use the front-ends.** `bin/cosmocc` and `bin/cosmoc++` refuse an add-on from another release
  and a path containing a space. Calling `libexec/cosmocc/bin/cosmocc` directly skips those checks,
  and a skewed add-on then compiles with a clang it was not verified against.
- **`-fportcosmo` is GCC-only here.** superconfigure's own clang carries that patch; the bundle's
  clang does not, and `-mclang` never passes the flag.
- **No spaces in paths.** cosmocc cannot handle a toolchain path, `TMPDIR` or argument that contains
  a space. The front-ends exit 2 when the bundle sits under such a path; move the bundle.
- Other cosmocc tools (`apelink`, `cosmoar`, `x86_64-unknown-cosmo-cc`, and so on) are under
  `libexec/cosmocc/bin/`. On macOS arm64, the first run of an APE compiles the APE loader from
  `ape-m1.c` with the system `cc`, as upstream documents.

## Layout

| Path | What |
| --- | --- |
| `bin/cosmocc`, `bin/cosmoc++` | Front-ends (POSIX sh). They check the version and path, then run `libexec/cosmocc/bin/cosmocc` or `cosmoc++` |
| `libexec/cosmocc/` | cosmocc 5.1.0 (see "What is repackaged") |
| `libexec/cosmocc/libexec/clang` | Wrapper: `<bundle>/bin/clang --no-default-config "$@"`, located relative to itself |
| `share/cosmo/cosmo.addon.json` | Version (the bundle it pairs with), pins, and the corresponding-source list |
| `share/cosmo/licenses/` | GPL/LGPL texts from cosmocc, Cosmopolitan's ISC `LICENSE`, cosmocc's README |

## What is repackaged

Stage 66 (`BUILD_COSMO=yes`) builds no compiler:

1. It extracts the pinned `cosmocc-5.1.0.zip` (`COSMOCC_SHA256`, the GitHub release asset digest)
   and checks every regular member against `src/cosmo/cosmocc-5.1.0.members.sha256` (see
   [Upstream re-uploads](#upstream-re-uploads)).
2. It replaces every GCC and binutils file with superconfigure `z0.0.70`'s `x86_64-gcc.zip` and
   `aarch64-gcc.zip`. These are the files that cosmopolitan 5.1.0's `tool/cosmocc/package.sh`
   pins (`COSMO_GCC_*_SHA256`); the stage fails if cosmocc ships a GCC/binutils file the overlay
   does not replace. Why the overlay is needed: the compilers in cosmocc-5.1.0.zip came from an
   unpublished local build, while the z0.0.70 zips have published recipes. The zip's own
   `ld.bfd` and `*-linux-cosmo-g++` are copies of that build's `ld` and `c++`; the overlay
   replaces them too.
3. It applies cosmopolitan's own trims (`*-cpp`, `*-gcc-*`, `*-gprof`, `*-strings`), drops
   `gmake` and `ctags` (GPL tools built from the cosmopolitan tree), replaces `libexec/clang`
   with the wrapper, applies `src/patches/cosmocc/`, and sets the executable bit on every APE, ELF
   and script under `bin/` and `libexec/`. The stage also drops `bin/clang-format`, which was built
   from superconfigure's LLVM; the bundle ships its own `bin/clang-format`.

The corresponding sources of the shipped GPL/LGPL binaries are published once per release as
`elide-toolchain-<ver>-cosmo-sources.tar.xz` (`scripts/cosmo-sources.sh`). It contains:

- superconfigure at tag z0.0.70 (git archive)
- `jart/gcc` at `COSMO_GCC_REV` (git archive)
- binutils 2.47
- GMP 6.3.0, MPFR 4.2.0, MPC 1.3.0 and ISL 0.18

Each file is pinned by SHA-256 in `versions.env`. How these sources are bound to the binaries is
inferred, not attested upstream; see [THIRD_PARTY.md](../THIRD_PARTY.md).

The superconfigure and gcc pins are GitHub `archive/<sha>.tar.gz` tarballs. GitHub generates these on
request and has changed their bytes before, without any change to the tree. If that happens, the
sources step fails closed on the checksum and nothing is published.

To fix it:
1. Download the new tarball.
2. Confirm that its extracted tree matches the old one. Compare against `git archive` of the same
   commit, or `diff -r` against the previously published tarball.
3. Update `COSMO_SRC_SUPERCONFIGURE_SHA256` or `COSMO_SRC_GCC_SHA256`.

## Upstream re-uploads

Upstream replaced the 5.1.0 asset in place twice on 2026-12-14, keeping its name and URL. The
`cosmo.zip` mirror changed at the same time.

| Time (UTC) | SHA-256 | Change |
| --- | --- | --- |
| Original | `cae69b5f…8f17` | Initial upload |
| 13:37 | `025f8524…8aa6` | Executable bits set on the tools (jart/cosmopolitan#1546); the content appears unchanged |
| 14:22 | `5b315854…ca69` (current pin) | Adds `ld.bfd` and `*-linux-cosmo-g++` as copies of `ld` and `c++` |

The zip's sha256 is the gate: a replaced asset fails stage 66 closed. To re-pin:

1. Download the new zip.
2. Diff its members against the committed manifest:
   `scripts/cosmo-members.py NEW.zip | diff src/cosmo/cosmocc-5.1.0.members.sha256 -`.
3. Review every changed member. Check that `bin/cosmocc` still takes the patch, that every
   GCC/binutils file is still covered by the overlay, and whether any new file needs a license
   note.
4. Write the new output to the manifest and set `COSMOCC_SHA256` to the asset digest.
5. Let the cosmo CI job verify all three platforms.

## Verification

`scripts/verify/cosmo.sh` extracts the bundle and the add-on under a path without spaces, then
checks the following on each host (linux-amd64, linux-arm64, darwin-arm64):

- C and C++ fixtures, built in one call with `-mclang` and without it, run and report the
  expected compiler.
- The objects carry the bundle clang's version string, for both architectures.
- A config-file canary passes. It is a cfg that the bundle's clang provably loads and the wrapper
  must ignore.
- The layout checks pass: wrapper, overlay, trims, patch and licenses.
- The front-ends refuse a skewed version, a missing add-on and a path containing a space.
- The C/C++ checks pass again after the bundle is moved to another path.

The CI job is `job.cosmo.yml`; see [CI](ci.md).
