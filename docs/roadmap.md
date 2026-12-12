# Roadmap: November 2026–November 2027

This is the intended direction, not a release-date guarantee. Propose changes in
GitHub Issues; the project lead prioritizes them with maintainers.

1. Make releases easier to adopt: concise installation instructions, explicit
   compatibility and sanitizer matrices, verified provenance, and complete license
   inventories for each distributed bundle.
2. Maintain LLVM, Rust compatibility, native libraries, and upstream security fixes
   while preserving the documented glibc/macOS and CPU baselines. Explain any future
   baseline change in release notes and migration instructions.
3. Keep fast PR triage and reliable full native validation; measure cache hit rates
   and build times without weakening cache correctness or runner trust boundaries.
4. Close the [OpenSSF evidence gaps](openssf.md): production coverage, automated style
   checks, repeatable artifact experiments, secure-development review, and demonstrated
   release continuity. Pursue Passing and then Silver with auditable evidence.
5. Expand regression cases for fat/distributed ThinLTO, clangd, allocator ownership,
   and sanitizer add-ons as adopter reports expose gaps.

Control-flow hardening ([reference](reference.md#control-flow-hardening)): the next planned
piece of work is marked glibc-floor startup objects. glibc 2.17's `crt1.o`, `Scrt1.o`,
`gcrt1.o`, `crti.o`, `crtn.o`, `libc_nonshared.a` and `libpthread_nonshared.a` carry no CET
or BTI note, so every output linked against the gnu sysroot is unmarked, including GraalVM
native-image links that use this bundle's gnu clang as the native compiler. The plan is to
rebuild those objects from glibc 2.17 sources with property notes and landing pads, keeping
the 2.17 ABI floor. The linker computes the output property only from relocatable inputs, so
the `libc.so.6` and loader stubs are out of scope. Once it lands, a `-z cet-report=error` test
link against the gnu sysroot becomes a standing check.

Not planned: `endbr64` in musl libc by hand-patching its assembly. A consumer that needs
GraalVM software CFI (`-H:CFI=SW`) on musl should start from upstream GraalVM's sandbox
toolchain work (`graalvm/musl` and the `x86_64-unknown-linux-musl_swcfi` triple in
`graalvm/llvm-project`) instead. arm64e, Arm GCS and CFI for aarch64 are also not planned.

Windows, cross-OS/cross-architecture bundles, arbitrary CPU baselines, and sandboxing
hostile compiled programs are outside this roadmap. A higher Scorecard score alone
is not a reason to weaken review or rewrite historical releases.
