# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Host detection and target-triple mapping.

detect_host_os() {
  case "$(uname -s)" in
    Linux) echo linux ;;
    Darwin) echo darwin ;;
    *) die "unsupported host OS: $(uname -s)" ;;
  esac
}

detect_host_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *) die "unsupported host arch: $(uname -m)" ;;
  esac
}

# bundle_triples OS ARCH — target triples contained in the bundle for OS/ARCH.
bundle_triples() {
  case "$1-$2" in
    linux-amd64)  echo "x86_64-unknown-linux-musl x86_64-unknown-linux-gnu" ;;
    linux-arm64)  echo "aarch64-unknown-linux-musl aarch64-unknown-linux-gnu" ;;
    darwin-amd64) die "darwin-amd64 is not a supported bundle (use darwin-arm64)" ;;
    darwin-arm64) echo "arm64-apple-darwin" ;;
    *) die "unsupported bundle: $1-$2" ;;
  esac
}

triple_cpu() { printf '%s\n' "${1%%-*}"; }

triple_libc() {
  case "$1" in
    *-linux-musl) echo musl ;;
    *-linux-gnu) echo gnu ;;
    *-apple-darwin) echo darwin ;;
    *) die "unknown triple: $1" ;;
  esac
}

triple_os() {
  local libc
  libc="$(triple_libc "$1")" || return 1
  if [ "$libc" = darwin ]; then echo darwin; else echo linux; fi
}

cpu_to_arch() {
  case "$1" in
    x86_64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *) die "unknown cpu: $1" ;;
  esac
}

kernel_arch() {
  case "$1" in
    x86_64) echo x86 ;;
    aarch64) echo arm64 ;;
    *) die "no kernel arch for cpu $1" ;;
  esac
}

# glibc_loader CPU — sysroot-relative path of the glibc dynamic loader (PT_INTERP minus leading /).
glibc_loader() {
  case "$1" in
    x86_64) echo lib64/ld-linux-x86-64.so.2 ;;
    aarch64) echo lib/ld-linux-aarch64.so.1 ;;
    *) die "no glibc loader for cpu $1" ;;
  esac
}

musl_loader() { printf 'lib/ld-musl-%s.so.1\n' "$1"; }

# memprof_supported TRIPLE — compiler-rt's memprof runtime exists for x86_64 Linux only
# (AllSupportedArchDefs.cmake:96, config-ix.cmake:842) and refuses static linking
# (memprof_rtl.cpp:181), which rules out musl. Profiles from it apply to every triple.
memprof_supported() { [ "$1" = x86_64-unknown-linux-gnu ]; }

# elidealloc_backend TRIPLE — libelidealloc-shim's build-time backend: mimalloc where mimalloc is
# the process allocator (gnu, linked with -lmimalloc; musl with MUSL_USE_MIMALLOC), else forward.
elidealloc_backend() {
  case "$(triple_libc "$1")" in
    gnu) echo mimalloc ;;
    musl) if is_yes "${MUSL_USE_MIMALLOC:-yes}"; then echo mimalloc; else echo forward; fi ;;
    *) echo forward ;;
  esac
}

# musl_gcc_prefix TRIPLE — GCC-style prefix GraalVM looks for, e.g. x86_64-linux-musl.
musl_gcc_prefix() { printf '%s-linux-musl\n' "$(triple_cpu "$1")"; }

rust_triple() {
  case "$1" in
    arm64-apple-darwin) echo aarch64-apple-darwin ;;
    *) echo "$1" ;;
  esac
}

# bundle_triple_for_rust RUST_TRIPLE — the bundle's name for a Rust triple (inverse of rust_triple).
bundle_triple_for_rust() {
  case "$1" in
    aarch64-apple-darwin) echo arm64-apple-darwin ;;
    *) echo "$1" ;;
  esac
}

# rust_host_triple OS ARCH — Rust's triple for the host the bundled rustc and cargo run on.
rust_host_triple() {
  case "$1-$2" in
    linux-amd64)  echo x86_64-unknown-linux-gnu ;;
    linux-arm64)  echo aarch64-unknown-linux-gnu ;;
    darwin-arm64) echo aarch64-apple-darwin ;;
    *) die "no bundled Rust for $1-$2" ;;
  esac
}

# rust_pin COMPONENT RUST_TRIPLE url|sha256 — the official archive of a RUST_TOOLCHAIN component
# (rustc, cargo, rust-std) and its versions.env RUST_SHA256_<COMPONENT>_<TRIPLE> digest.
rust_pin() {
  local v
  case "$3" in
    url) printf 'https://static.rust-lang.org/dist/%s/%s-%s-%s.tar.xz\n' \
      "${RUST_TOOLCHAIN#*-}" "$1" "${RUST_TOOLCHAIN%%-*}" "$2" ;;
    sha256) v="RUST_SHA256_${1}_$2"; v="${v^^}"; v="${v//-/_}"; printf '%s\n' "${!v:-}" ;;
    *) die "rust_pin: unknown field $3" ;;
  esac
}

# bundle_triple_for_libc LIBC — the bundle triple (from $ALL_TARGETS) using LIBC (musl|gnu).
bundle_triple_for_libc() {
  local t
  for t in $ALL_TARGETS; do
    if [ "$(triple_libc "$t")" = "$1" ]; then echo "$t"; return 0; fi
  done
  return 1
}

sysroot_of() { printf '%s/sysroot/%s\n' "$BUNDLE_DIR" "$1"; }

march_for() {
  case "$1" in
    x86_64-unknown-linux-*) echo "$MARCH_AMD64" ;;
    aarch64-unknown-linux-*) echo "$MARCH_ARM64" ;;
    *) echo "" ;;
  esac
}

mtune_for() {
  case "$1" in
    x86_64-unknown-linux-*) echo "$MTUNE_AMD64" ;;
    aarch64-unknown-linux-*) echo "$MTUNE_ARM64" ;;
    *) echo "" ;;
  esac
}

# cpu_tuning_flags TRIPLE — -march/-mtune for Linux triples; empty for darwin (cflags profile decides).
cpu_tuning_flags() {
  local m
  m="$(march_for "$1")"
  if [ -n "$m" ]; then printf -- '-march=%s -mtune=%s\n' "$m" "$(mtune_for "$1")"; else echo ""; fi
}

# hardening_flags TRIPLE — the control-flow marker flag for Linux code we compile: CET (IBT and
# shadow stack) on x86_64, BTI and PAC on aarch64; empty elsewhere. It only instruments the code and
# marks the objects; enforcement depends on the CPU, kernel, loader and every linked input.
hardening_flags() {
  case "$1" in
    x86_64-*-linux-*) echo "-fcf-protection=full" ;;
    aarch64-*-linux-*) echo "-mbranch-protection=standard" ;;
    *) echo "" ;;
  esac
}

# runtime_cet_cmake_args TRIPLE — LLVM runtimes CMake options for CET on x86_64 Linux, one per
# line; nothing elsewhere. -fcf-protection=full alone marks libunwind but leaves its shadow-stack
# unwinding compiled out (src/shadow_stack_unwind.h needs __CET__ and __SHSTK__):
# LIBUNWIND_ENABLE_CET adds -mshstk. COMPILER_RT_ENABLE_CET marks the builtins and crt objects.
# Arm GCS (LIBUNWIND_ENABLE_GCS) is a non-goal (spec 2026-12-11 section 1).
runtime_cet_cmake_args() {
  case "$1" in
    x86_64-*-linux-*) printf '%s\n' -DLIBUNWIND_ENABLE_CET=ON -DCOMPILER_RT_ENABLE_CET=ON ;;
    *) ;;
  esac
}

# arch_flags TRIPLE — cpu_tuning_flags followed by hardening_flags: the flags every toolchain-layer
# build (runtimes, sanitizer runtimes, mimalloc, LLVM) and every component compile uses.
arch_flags() {
  local c h
  c="$(cpu_tuning_flags "$1")"
  h="$(hardening_flags "$1")"
  if [ -n "$c" ] && [ -n "$h" ]; then printf '%s %s\n' "$c" "$h"; else printf '%s\n' "$c$h"; fi
}

# llvm_prebuilt_pin OS ARCH url|sha256 — the pinned official LLVM release tarball (versions.env
# LLVM_PREBUILT_LINUX_<ARCH>_{URL,SHA256}) usable as the Linux stage-1 compiler; empty if none.
llvm_prebuilt_pin() {
  [ "$1" = linux ] || return 0
  local v
  v="LLVM_PREBUILT_LINUX_${2^^}_${3^^}"
  printf '%s\n' "${!v:-}"
}

# default_stage1_source OS ARCH — prebuilt on Linux when a pin exists for ARCH, else build (darwin's
# stage 10 builds the shipped LLVM itself, so there is nothing to download there).
default_stage1_source() {
  if [ "$1" = linux ] && [ -n "$(llvm_prebuilt_pin "$1" "$2" url)" ]; then echo prebuilt; else echo build; fi
}

# check_stage1_source OS ARCH SOURCE — fail on an unknown STAGE1_SOURCE, or prebuilt without a pin.
check_stage1_source() {
  case "$3" in
    build) return 0 ;;
    prebuilt)
      [ "$1" = linux ] || die "STAGE1_SOURCE=prebuilt applies to Linux only (darwin's stage 10 builds the shipped LLVM)"
      if [ -z "$(llvm_prebuilt_pin "$1" "$2" url)" ] || [ -z "$(llvm_prebuilt_pin "$1" "$2" sha256)" ]; then
        die "STAGE1_SOURCE=prebuilt: no LLVM_PREBUILT_LINUX_${2^^}_{URL,SHA256} in versions.env"
      fi
      ;;
    *) die "STAGE1_SOURCE must be prebuilt or build (got $3)" ;;
  esac
}
