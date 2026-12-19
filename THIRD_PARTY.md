# Third-party components

The root Apache-2.0 OR MIT license covers first-party code only. Source submodules,
patch context, dependencies of the setup action, and bundled libraries retain
their upstream copyrights, notices, and licenses.

The machine-readable source inventory is `.gitmodules` plus gitlinks and
`versions.env`. Downloaded inputs have URL/version/hash declarations in
`versions.env` and the consuming stages. `action/package.json` and `action/bun.lock`
record the setup action's dependencies. Every bundle includes `manifest.json` and
`sbom.cdx.json` under `share/elide-toolchain/`; releases also carry an external SBOM.
These inventories are not a license-compliance certification.

Major sources include LLVM/Clang (Apache-2.0 with LLVM exceptions), musl (MIT),
Safe C / Safe C++ (the `safe-c` submodule, `elide-tools/safe-c` branch `elide/23.x`: the
safe-c-project fork of swiftlang's llvm-project, Apache-2.0 with LLVM exceptions; built only into
the separate `-safe-c` add-on, which ships its `LICENSE.TXT` under `share/safe-c/licenses/`),
Cosmopolitan (see below; only in the separate `-cosmo` add-on),
the official Rust toolchain binaries (Apache-2.0 OR MIT, with the third-party
notices shipped under `share/elide-toolchain/licenses/rust/`),
host build tools built from pinned upstream source tarballs (stage 56: NetBSD `bmake` under
BSD-3-Clause with BSD-2-Clause `mk/` macros, `ninja` under Apache-2.0 with vendored BSD-2-Clause
`rapidhash` and MIT `emhash`, and `pkgconf` under ISC with NetBSD BSD-4-Clause `getopt_long.c`;
upstream notices shipped under `share/elide-toolchain/licenses/{bmake,ninja,pkgconf}/`),
`libjpeg-turbo` (built from a pinned upstream tarball under IJG, BSD-3-Clause, and Zlib licenses —
this software is based in part on the work of the Independent JPEG Group; notices shipped under
`share/elide-toolchain/licenses/libjpeg-turbo/`),
`OpenBLAS` (including reference LAPACK via `C_LAPACK`, LAPACKE, and GotoBLAS2 kernels; built from a
pinned upstream tarball under BSD-3-Clause and BSD-3-Clause-Open-MPI, with notices shipped under
`share/elide-toolchain/licenses/openblas/`),
glibc (LGPL and associated notices), Linux UAPI headers (file-specific syscall
exceptions), and the libraries selected in `versions.env`. Consult each pinned
upstream source for the authoritative terms, including optional components and
transitive dependencies. The macOS SDK is supplied by the user's Xcode installation
and is not redistributed as part of this project's license grant.

The gnu sysroot's glibc is CentOS 7.9's glibc 2.17 (`GLIBC_RPM_RELEASE`): the
prebuilt RPMs, except `crt1.o`, `Scrt1.o`, `gcrt1.o`, `Mcrt1.o`, `crti.o`, `crtn.o`,
`libc_nonshared.a` and `libpthread_nonshared.a`, which stage 20 rebuilds from the pinned
source RPM (`GLIBC_SRPM_URL`, `glibc-2.17-326.el7_9.src.rpm`, with its RHEL patches) plus
the maintained patches in `src/patches/glibc-crt/`. Those files remain glibc's, under the same
terms as the RPM files they replace. Every compiled source's header (the SRPM's tree after its
%prep patches) grants LGPL-2.1-or-later, and all but four add glibc's exception permitting
unlimited linking of the compiled file with other programs: `csu/init.c`, `csu/gmon-start.c`
and aarch64's `sysdeps/aarch64/start.S` and `sysdeps/unix/sysv/linux/aarch64/__read_tp.S`
carry no such exception (x86_64's `start.S` does). The
source RPM, the patches and the stand-in configuration headers in `src/glibc-crt/` are the
corresponding source.

The `-cosmo` add-on (docs/cosmo.md) redistributes cosmocc 5.1.0 (`jart/cosmopolitan` release
5.1.0: Cosmopolitan Libc, its libcxx and compiler-rt and its tools under ISC and other
permissive terms; Cosmopolitan's `LICENSE` ships as `share/cosmo/licenses/LICENSE.cosmopolitan`).
GCC 16.2 and GNU binutils 2.47 (GPL-3.0-or-later), statically linked with GMP, MPFR and MPC
(LGPL-3.0-or-later) and ISL (MIT), are taken from superconfigure `z0.0.70`'s
`x86_64-gcc.zip` and `aarch64-gcc.zip` (the SHA-256s cosmopolitan 5.1.0's
`tool/cosmocc/package.sh` pins) in place of the compilers inside the cosmocc zip; cosmocc's
GPL/LGPL texts ship under `share/cosmo/licenses/`. GNU make, ctags and the clang-format built
from superconfigure's LLVM are removed. Each release
publishes `elide-toolchain-<ver>-cosmo-sources.tar.xz` with the corresponding sources, each pinned by
SHA-256 in `versions.env` (`COSMO_SRC_*`): superconfigure at tag `z0.0.70`
(commit `d3b8ea81208f3985a6cae3f796e1b54cb0d5879f`; build recipes and the binutils patch
`compiler/binutils/minimal.diff`), `jart/gcc` commit `87d91c9cfc5293fa1a4ba7573bd4c1d41fe0a075`
(branch `portcosmo-16.2`), binutils-2.47.tar.gz, gmp-6.3.0, mpfr-4.2.0, mpc-1.3.0 and isl-0.18
(the GNU tarballs match superconfigure's `check.signature` pins).
**That binding is inferred from timing, not attested upstream.** superconfigure clones the GCC
branch without recording a commit or checksum. `87d91c9` is the branch's only push ever
(2026-12-10T15:51Z per GitHub's activity log); the zips' GCC binaries carry the zip-local time
2026-12-10 07:57, which is 15:57Z if the builder ran on US Pacific time (consistent with the
zips' 17:10Z upload). The binutils binaries carry 07:53; the binutils patch level is taken to be
`compiler/binutils/minimal.diff` at the tag, since the only later change to it (commit `5187b806`,
a Windows mmap fix) was committed on 2026-12-13, after the zips were published. The bundle's clang
replaces the clang cosmocc ships; nothing of superconfigure's LLVM is redistributed. The
superconfigure and gcc pins are GitHub-generated `archive/<sha>.tar.gz` tarballs. GitHub may change
their bytes without changing their tree, so a checksum mismatch fails the sources step closed.
Re-pin only after confirming that the extracted tree is unchanged (docs/cosmo.md).
Upstream replaced `cosmocc-5.1.0.zip` in place twice on 2026-12-14:

1. `cae69b5f…` to `025f8524…` set the tools' executable bits (jart/cosmopolitan#1546).
2. `025f8524…` to the pinned `5b315854…` added `ld.bfd` and `*-linux-cosmo-g++`, which are
   copies of the zip's own `ld` and `c++`. The overlay replaces them with the z0.0.70 files.

`src/cosmo/cosmocc-5.1.0.members.sha256` pins every regular member as well as the zip digest, so
a future re-upload shows exactly what changed. The re-pin procedure is in docs/cosmo.md.

Package metadata preserves first-party license texts and the LLVM notices already
collected by stage 90. A complete per-component distribution notice and source-offer
audit remains required before claiming license completeness for all bundled static
libraries and downloaded RPM contents. See [OpenSSF remaining work](docs/openssf.md).
Do not remove upstream notices or assume the root license relicenses a binary bundle.
