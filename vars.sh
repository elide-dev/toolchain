# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash disable=SC2034
# Local build knobs. Each may also be set in the environment.

# Components (registry and build order: scripts/lib/components.sh)
BUILD_ZLIB_NG=${BUILD_ZLIB_NG:-yes}
BUILD_ZSTD=${BUILD_ZSTD:-yes}
# libjpeg-turbo (static libjpeg API v6.2): required by Python native builds (e.g. Pillow).
BUILD_LIBJPEG_TURBO=${BUILD_LIBJPEG_TURBO:-yes}
# OpenBLAS (static BLAS/CBLAS/LAPACK/LAPACKE via C_LAPACK): required by scientific Python (e.g. SciPy).
BUILD_OPENBLAS=${BUILD_OPENBLAS:-yes}
# Brotli, Snappy, LZ4 and CRC32C: no Elide consumer links them (runtime's brotli is pure Rust).
BUILD_BROTLI=${BUILD_BROTLI:-no}
BUILD_SNAPPY=${BUILD_SNAPPY:-no}
BUILD_LZ4=${BUILD_LZ4:-no}
BUILD_CRC32C=${BUILD_CRC32C:-no}
BUILD_AWS_LC=${BUILD_AWS_LC:-yes}
BUILD_OPENSSL=${BUILD_OPENSSL:-no}
BUILD_ZLIB=${BUILD_ZLIB:-no}
BUILD_SQLITE=${BUILD_SQLITE:-no}
BUILD_SQLITE3ELIDE=${BUILD_SQLITE3ELIDE:-yes}   # libsqlite3elide (SQLite + sqlite-jni shim)
BUILD_SQLCIPHER=${BUILD_SQLCIPHER:-no}
BUILD_CAPNP=${BUILD_CAPNP:-no}
BUILD_HIREDIS=${BUILD_HIREDIS:-no}
BUILD_LEVELDB=${BUILD_LEVELDB:-no}

# musl
MUSL_USE_MIMALLOC=${MUSL_USE_MIMALLOC:-yes}
MUSL_USE_LTO=${MUSL_USE_LTO:-yes}

# mimalloc
MIMALLOC_SECURE=${MIMALLOC_SECURE:-OFF}
MIMALLOC_GUARDED=${MIMALLOC_GUARDED:-OFF}

# LLVM feature patches (src/patches/llvm, '# requires:' headers) and tools
LLVM_DEDUBB=${LLVM_DEDUBB:-yes}           # DeduBB codegen; inert without -dedubb-directives
BUILD_PROPELLER=${BUILD_PROPELLER:-yes}   # stage 45: generate_propeller_profiles (Linux)
BUILD_FLANG=${BUILD_FLANG:-no}            # stage 57: LLVM Flang Fortran compiler + static flang-rt

# Verification
REQUIRE_LBR=${REQUIRE_LBR:-no}            # yes: the live Propeller check fails instead of skipping

# Build behaviour
USE_SCCACHE=${USE_SCCACHE:-no}
USE_CCACHE=${USE_CCACHE:-auto}            # ccache for CMake builds (auto: when on PATH); wins over sccache
STAGE1_SOURCE=${STAGE1_SOURCE:-}          # prebuilt|build; empty: prebuilt on Linux when versions.env pins one
# Sanitizers: runtimes (+ libFuzzer) in the main bundle; per-sanitizer add-on archives (Linux gnu
# triples; CI builds them only on push to main and on release).
BUILD_SANITIZERS=${BUILD_SANITIZERS:-yes}
BUILD_SANITIZER_VARIANTS=${BUILD_SANITIZER_VARIANTS:-no}
REQUIRE_CONTAINER_CHECKS=${REQUIRE_CONTAINER_CHECKS:-no}
# Safe C / Safe C++ add-on (stage 65, docs/safe-c.md): needs the safe-c submodule checked out
# (update = none). CI builds it in its own job (job.safe-c.yml).
BUILD_SAFE_C=${BUILD_SAFE_C:-no}
# Cosmopolitan add-on (stage 66, docs/cosmo.md): repackages the pinned cosmocc; no compiler build.
# CI builds it in its own job (job.cosmo.yml).
BUILD_COSMO=${BUILD_COSMO:-no}
