# glibc 2.17 startup objects with control-flow markers

Issue [#78](https://github.com/elide-dev/toolchain/issues/78). The gnu sysroot's glibc is
CentOS 7.9's prebuilt glibc 2.17 RPMs. Their `crt1.o`, `Scrt1.o`, `gcrt1.o`, `Mcrt1.o`,
`crti.o`, `crtn.o`, `libc_nonshared.a` and `libpthread_nonshared.a` have no CET or BTI property
note. The linker ANDs that note across relocatable inputs, so they left every gnu output
unmarked. Stage 20 (`build_glibc_crt` in `scripts/lib/glibc-crt.sh`) rebuilds exactly those
eight files from glibc's sources with the stage-1 clang and installs them over the RPM's.
Everything else (`libc.so.6`, the loader, `libc.a`, `libpthread.a`, ...) stays the RPM's.

## Inputs

- Source: `GLIBC_SRPM_URL` / `GLIBC_SRPM_SHA256` (`versions.env`), CentOS 7.9's
  `glibc-2.17-326.el7_9.src.rpm`. The SHA256 is the digest in the vault's
  `7.9.2009/updates/Source` repodata (`primary.xml.gz`), and the download was checked against
  it. The binary RPMs are `326.el7_9.3`, but the vault publishes no `326.el7_9.3` source RPM.
  CentOS's git imports (`imports/c7/glibc-2.17-326.el7_9` and `…-326.el7_9.3`, archived at
  gitlab.com/CentOS/Archives/git.centos.org/rpms/glibc) show that the `.3` release adds only
  `glibc-RHEL-31803.patch` and `glibc-RHEL-34263-{1..10}.patch`. Those touch
  `iconvdata/iso-2022-cn-ext.c`, `iconvdata/Makefile`, `iconvdata/tst-iconv-iso-2022-cn-ext.c`,
  `inet/netgroup.h` and `nscd/netgroupcache.c`, none of which any of these objects compiles or
  includes (checked with `-MD` dependency output).
- `%prep`: both tarballs (`%setup -b1`), then every `%patchN -p1` / `%patch -P N -p1` in spec
  order (980 patches; the three in `%ifarch %{arm}` are skipped), applied with `patch --fuzz=0`,
  then the spec's `verify.md5` check (`glibc_srpm_patches`, `glibc_crt_prepare`).
- `src/patches/glibc-crt/`: our two maintained patches (below).

## Files here

- `objects.txt`: what to compile, link (`ld -r`) and archive, per CPU. The compile list,
  flavors and archive member order come from the CentOS build logs
  (buildlogs.centos.org `c7.2009.u.{x86_64,aarch64}/glibc/20220518155*/2.17-326.el7_9.*/build.log`)
  and the RPMs' `llvm-ar t`. aarch64's `libc_nonshared.a` has one more member, `__read_tp.oS`.
  `Mcrt1.o` is compiled from an empty C file, as glibc does.
- `sysdirs.<cpu>`: the include path configure chose ("checking sysdep dirs" plus the add-ons),
  copied from the same build logs.
- `config.h`: the configure results these files read (weak/set/previous directives,
  `PI_STATIC_AND_HIDDEN` on x86_64 only, `__LINUX_KERNEL_VERSION` and `__ABI_TAG_VERSION`:
  2.6.32 on x86_64, 3.7.0 on aarch64, the ABI tags of the RPM's `crt1.o`).
- `libc-modules.h`: the `MODULE_*` numbering `gen-libc-modules.awk` generates; only
  distinctness and the order around `MODULE_LIBS_BEGIN` matter.
- `abi-tag.h`: what `csu/Makefile` derives from `abi-tags` for Linux.
- `gnu-property.h`: force-included into every assembler source. It defines `_CET_ENDBR`,
  `BTI_C` and `BTI_JC` and emits the `.note.gnu.property` note (x86_64: `__CET__`, so IBT and
  SHSTK; aarch64: BTI only, since none of these routines signs its return address).

Other generated headers come from the sysroot, which at that point holds the stage 00 UAPI
headers and the RPM's own installed glibc 2.17 headers: `bits/stdio_lim.h` (generated in a
glibc build) and `limits.h` resolve there. Everything else resolves in the source tree, as in
the CentOS build.

## Flags

As in the build logs, run from the source subdirectory: `-I../include -I<obj> <sysdirs> -I..
-I../libio -I.`, `-nostdinc` with clang's resource headers and the sysroot,
`-D_LIBC_REENTRANT -include libc-modules.h -DMODULE_NAME=<libc|libpthread> -include
../include/libc-symbols.h`.

- C: `-std=gnu99 -fgnu89-inline -DNDEBUG -O3 -fasynchronous-unwind-tables
  -fmerge-all-constants -frounding-math -fstack-clash-protection -g -fno-stack-protector`
  (`-mtune=generic` on x86_64). gcc 4.8's warning set is not reproduced; the one clang
  warning that changes the output, `-Wignored-attributes`, is an error.
- Assembler: `-DASSEMBLER -g -Wa,--noexecstack -include gnu-property.h`.
- `.o`: `-fno-pic` (configure: "-fPIC is default... no"); `.os` (`Scrt1.o`'s `start.os`):
  `-DPIC -DSHARED`; `.oS` (archive members): `-fPIC -DPIC -DLIBC_NONSHARED=1`.
- Control flow: `hardening_flags` (`-fcf-protection=full` / `-mbranch-protection=standard`).
  No LTO: these are native objects in every link.

## Patches (`src/patches/glibc-crt/`)

1. `0001-cet-bti-landing-pads.patch`: `_CET_ENDBR` at `_start`, `_init` and `_fini` (x86_64);
   `BTI_C` at `_init`, `_fini` and `__read_tp`, `BTI_JC` at `_start` (aarch64), so a loader
   may reach `_start` with `br` through any register. `__libc_csu_init` and `__libc_csu_fini`,
   which `__libc_start_main` calls through pointers, are C and get their landing pads
   (`endbr64`; `paciasp` / `bti c`) from the compiler.
2. `0002-clang-hidden-stat-wrappers.patch`: the `stat`/`mknod` family in `libc_nonshared.a`
   re-defines functions a header already defined `extern inline` (gnu_inline) and marks them
   hidden afterwards. gcc merges those attributes; clang ignores them, which would export
   `stat`, `fstat64`, `__stat`, `__mknod`, ... with default visibility from every DSO linking
   `libc_nonshared.a`. The patch declares `__stat`/`__mknod` hidden on their prototypes and
   drops the public extern-inline wrappers while building `LIBC_NONSHARED` members.

## Checks

- Stage 20 refuses to install unless every rebuilt file defines and requires exactly the RPM
  file's global symbols, member by member: name, binding, visibility, defined/undefined and
  type (`glibc_crt_symtab`). `_GLOBAL_OFFSET_TABLE_` is ignored: gcc 4.8 references it where
  clang uses GOTPCREL relocations alone. The RPM's table goes to
  `$OUT_DIR/glibc-crt-symbols.txt`, and the files leave `glibc-files.txt`, so stage 95's marker
  scan covers them.
- Stage 95: `check_glibc_crt_symbols`, `check_cet_report_link` (`scripts/verify/hardening.sh`).

## Spike (2026-12-13, host clang 23.1.0, not the CI build)

Both CPUs were built in a scratch directory with `build_glibc_crt` itself, against the
RPM-extracted sysroot (x86_64: host UAPI headers; aarch64: CentOS `kernel-headers-4.18.0`).

- Symbol tables: identical to the RPM's for all eight files on x86_64 and aarch64, after patch
  2 (before it, ten `libc_nonshared.a` symbols came out `GLOBAL DEFAULT` instead of hidden).
- Notes: every object and every archive member carries `x86 feature: IBT, SHSTK` (x86_64) or
  `aarch64 feature: BTI` (aarch64; C members `BTI, PAC, GCS`). `ld.lld -r` keeps one merged
  note in `crt1.o`, `Scrt1.o` and `gcrt1.o`. The `NT_GNU_ABI_TAG` notes match (2.6.32, 3.7.0).
- Landing pads (`llvm-objdump -d`): `_start`, `_init`, `_fini`, `__libc_csu_init` and
  `__libc_csu_fini` start with `endbr64` (x86_64); `_start` with `bti jc`, `_init`/`_fini`/
  `__read_tp` with `bti c`, `__libc_csu_init` with `paciasp`, `__libc_csu_fini` with `bti c`.
- Links with `ld.lld` against the full 2.17 sysroot: a CET-marked `hello.c` PIE (with gcc's
  marked `crtbeginS.o`) fails `-z cet-report=error` on the RPM's `Scrt1.o`, `crti.o`,
  `libc_nonshared.a(elf-init.oS)` and `crtn.o`, and links clean with the rebuilt files; the
  output is `IBT, SHSTK` and runs. The same for `-pg` with `gcrt1.o`. aarch64: the RPM's files
  fail `-z bti-report=error` the same way; the rebuilt ones link clean to a `BTI` output that
  runs under qemu-aarch64 with the 2.17 loader. `-static`: the rebuilt `crt1.o`, `crti.o` and
  `crtn.o` are not reported; all 357 reported inputs are `libc.a` members (plus host runtime
  objects that the bundle replaces with marked ones). The static link needs `libpthread.a`
  linked whole under lld.
- Not shown: run-time enforcement. glibc 2.17's loader enforces neither CET nor BTI, qemu-user
  did not enforce BTI on a dynamic executable, and the build host does not enforce CET.
