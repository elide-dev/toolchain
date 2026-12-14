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
the official Rust toolchain binaries (Apache-2.0 OR MIT, with the third-party
notices shipped under `share/elide-toolchain/licenses/rust/`),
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

Package metadata preserves first-party license texts and the LLVM notices already
collected by stage 90. A complete per-component distribution notice and source-offer
audit remains required before claiming license completeness for all bundled static
libraries and downloaded RPM contents. See [OpenSSF remaining work](docs/openssf.md).
Do not remove upstream notices or assume the root license relicenses a binary bundle.
