# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# shellcheck shell=bash
# Load libraries and configuration; compute build directories. Sourced by build.sh
# (and by tests/stages/*.check.sh). Requires ROOT_DIR.
: "${ROOT_DIR:?ROOT_DIR must be set}"

# shellcheck source=scripts/lib/common.sh
source "$ROOT_DIR/scripts/lib/common.sh"
# shellcheck source=scripts/lib/platform.sh
source "$ROOT_DIR/scripts/lib/platform.sh"
# shellcheck source=scripts/lib/flags.sh
source "$ROOT_DIR/scripts/lib/flags.sh"
# shellcheck source=scripts/lib/cmake.sh
source "$ROOT_DIR/scripts/lib/cmake.sh"
# shellcheck source=scripts/lib/frontends.sh
source "$ROOT_DIR/scripts/lib/frontends.sh"
# shellcheck source=scripts/lib/sanitizers.sh
source "$ROOT_DIR/scripts/lib/sanitizers.sh"
# shellcheck source=scripts/lib/components.sh
source "$ROOT_DIR/scripts/lib/components.sh"
# shellcheck source=scripts/lib/glibc-crt.sh
source "$ROOT_DIR/scripts/lib/glibc-crt.sh"
# shellcheck source=scripts/lib/safe-c.sh
source "$ROOT_DIR/scripts/lib/safe-c.sh"
# shellcheck source=scripts/lib/cosmo.sh
source "$ROOT_DIR/scripts/lib/cosmo.sh"
# shellcheck source=scripts/verify/elf.sh
source "$ROOT_DIR/scripts/verify/elf.sh"

_caller_toolchain_version="${TOOLCHAIN_VERSION:-}"
# shellcheck source=versions.env
source "$ROOT_DIR/versions.env"
if [ -n "$_caller_toolchain_version" ]; then TOOLCHAIN_VERSION="$_caller_toolchain_version"; fi
unset _caller_toolchain_version
if [ -f "$ROOT_DIR/vars.sh" ]; then
  # shellcheck source=vars.sh
  source "$ROOT_DIR/vars.sh"
fi

HOST_OS="${ELIDE_HOST_OS:-$(detect_host_os)}"
HOST_ARCH="${ELIDE_HOST_ARCH:-$(detect_host_arch)}"
OUT_DIR="${ELIDE_OUT_DIR:-$ROOT_DIR/out/$HOST_OS-$HOST_ARCH}"
BUNDLE_DIR="$OUT_DIR/$TOOLCHAIN_NAME"
STAGE1_DIR="$OUT_DIR/stage1"
BUILD_DIR="$OUT_DIR/build"
STAMPS_DIR="$OUT_DIR/stamps"
CACHE_DIR="${ELIDE_CACHE_DIR:-$ROOT_DIR/out/cache}"
DIST_DIR="${ELIDE_DIST_DIR:-$ROOT_DIR/dist}"
TOOLCHAIN_ROOT="${TOOLCHAIN_ROOT:-$BUNDLE_DIR}"
ALL_TARGETS="$(bundle_triples "$HOST_OS" "$HOST_ARCH")"
TARGETS="${TARGETS:-$ALL_TARGETS}"
# OOM guard: compile jobs capped at one per 2 GiB of available memory, heavy links at one per 8 GiB.
_mem_gb="$(mem_gb)"
JOBS="${JOBS:-$(default_jobs "$(cpu_count)" "$_mem_gb")}"
LINK_JOBS="${LINK_JOBS:-$(default_link_jobs "$_mem_gb")}"
MEM_GB="$_mem_gb"
unset _mem_gb
LLVM_MAJOR="${LLVM_VERSION%%.*}"
STAGE1_SOURCE="${STAGE1_SOURCE:-$(default_stage1_source "$HOST_OS" "$HOST_ARCH")}"
export ROOT_DIR HOST_OS HOST_ARCH OUT_DIR BUNDLE_DIR STAGE1_DIR BUILD_DIR STAMPS_DIR CACHE_DIR \
  DIST_DIR TOOLCHAIN_ROOT ALL_TARGETS TARGETS JOBS LINK_JOBS MEM_GB LLVM_MAJOR TOOLCHAIN_VERSION \
  STAGE1_SOURCE
if ccache_enabled; then ccache_defaults; fi

if [ "$HOST_OS" = darwin ] && [ -z "${SDKROOT:-}" ] && command -v xcrun >/dev/null 2>&1; then
  SDKROOT="$(xcrun --show-sdk-path)"
  export SDKROOT
fi
