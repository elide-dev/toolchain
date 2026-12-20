#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Build an elide-toolchain bundle for the host OS/arch.
# Spec: docs/superpowers/specs/2026-10-04-universal-native-toolchain-design.md
set -euo pipefail

if [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  echo "ERROR: bash >= 4 is required (macOS: brew install bash)" >&2
  exit 1
fi

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
export ROOT_DIR

STAGES=(
  00-sources
  10-llvm-stage1
  20-libc-gnu
  21-libc-musl
  30-runtimes
  31-sanitizer-runtimes
  35-mimalloc
  36-llvm-deps
  40-llvm-stage2
  45-propeller
  50-components
  55-rust
  56-build-tools
  57-flang
  60-sanitizer-addons
  65-safe-c
  66-cosmo
  90-package
  95-verify
)
STAGES_DIR="${ELIDE_STAGES_DIR:-$ROOT_DIR/scripts/stages}"

usage() {
  cat <<'EOF'
Usage: ./build.sh [options]

  --from STAGE      run STAGE and every later stage, ignoring (and clearing) their stamps
  --only STAGE      run only STAGE, ignoring its stamp
  --targets LIST    comma-separated triples for per-target stages (default: all in bundle)
  --clean           delete out/<os>-<arch> first
  --dry-run         print the stages that would run, then exit
  -h, --help        show this help

Stages: 00-sources 10-llvm-stage1 20-libc-gnu 21-libc-musl 30-runtimes 31-sanitizer-runtimes
        35-mimalloc 36-llvm-deps 40-llvm-stage2 45-propeller 50-components 55-rust
        56-build-tools 57-flang 60-sanitizer-addons 65-safe-c 66-cosmo 90-package 95-verify
EOF
}

from="" only="" clean=no dry_run=no targets_arg=""
while [ $# -gt 0 ]; do
  case "$1" in
    --from) from="${2:?--from needs a stage}"; shift 2 ;;
    --only) only="${2:?--only needs a stage}"; shift 2 ;;
    --targets) targets_arg="${2:?--targets needs a list}"; shift 2 ;;
    --clean) clean=yes; shift ;;
    --dry-run) dry_run=yes; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# shellcheck source=scripts/lib/env.sh
source "$ROOT_DIR/scripts/lib/env.sh"

# Pre-preservation stamps certify stripped/no-debug outputs. Rebuild those stages
# once instead of treating an old local cache as evidence of debug generation.
preservation_epoch="$STAMPS_DIR/.debug-generation-v3"
if [ ! -f "$preservation_epoch" ] && [ -d "$STAMPS_DIR" ] &&
   [ -z "$from" ] && [ -z "$only" ] && [ "$clean" = no ]; then
  from=10-llvm-stage1
  log "debug preservation requires rebuilding cached stages from $from"
fi

if [ -n "$targets_arg" ]; then
  TARGETS=""
  for t in ${targets_arg//,/ }; do
    case " $ALL_TARGETS " in
      *" $t "*) TARGETS="$TARGETS $t" ;;
      *) die "target $t is not in the $HOST_OS-$HOST_ARCH bundle ($ALL_TARGETS)" ;;
    esac
  done
  TARGETS="${TARGETS# }"
  export TARGETS
fi

stage_index() {
  local i
  for i in "${!STAGES[@]}"; do
    if [ "${STAGES[$i]}" = "$1" ]; then echo "$i"; return 0; fi
  done
  die "unknown stage: $1"
}

LOG_DIR="$OUT_DIR/logs"
FAIL_TAIL_LINES="${FAIL_TAIL_LINES:-200}"

# free_gib DIR — whole GiB free on DIR's filesystem (POSIX df: Linux and macOS).
free_gib() { df -Pk "$1" 2>/dev/null | awk 'NR == 2 { printf "%d\n", $4 / 1048576 }'; }

# prune_build_trees STAGE — with PRUNE_BUILD_TREES=yes (CI), delete intermediate build trees as
# soon as no later stage reads them. A full build otherwise holds every tree (the -g stage-2 LLVM
# tree is the largest) while stage 90 writes the symbols directory and archives, which is the peak
# of its disk use. Off by default: local `--only`/`--from` reruns need those trees.
prune_build_trees() {
  is_yes "${PRUNE_BUILD_TREES:-no}" || return 0
  local d dirs=()
  case "$1" in
    # Stage 45 links llvm-propeller against the stage-2 tree's static libraries; nothing after it.
    45-propeller) dirs=("$BUILD_DIR/llvm-stage2" "$BUILD_DIR/propeller") ;;
    # Stage 57's mlir+clang+flang build tree is large; prune on Linux (macOS keeps it for dsymutil).
    57-flang) [ "$HOST_OS" = linux ] || return 0; dirs=("$BUILD_DIR/flang") ;;
    # On Linux, stages 90 and 95 read only the bundle, $DIST_DIR, $OUT_DIR/glibc-files.txt and
    # $OUT_DIR/glibc-crt-symbols.txt:
    # ELF tools carry their DWARF. Mach-O tools do not: stage 90's dsymutil reads it from the
    # object files under $BUILD_DIR/llvm that their debug maps name, so macOS keeps the trees.
    60-sanitizer-addons) [ "$HOST_OS" = linux ] || return 0; dirs=("$BUILD_DIR") ;;
    # The Safe C add-on is packaged by its own stage; nothing later reads its build tree.
    65-safe-c) dirs=("$BUILD_DIR/safe-c") ;;
    # So is the cosmo add-on.
    66-cosmo) dirs=("$BUILD_DIR/cosmo") ;;
    *) return 0 ;;
  esac
  for d in "${dirs[@]}"; do
    [ -d "$d" ] || continue
    log "pruning $d ($(du -sh "$d" 2>/dev/null | cut -f1)): no later stage reads it"
    rm -rf "$d"
  done
}

# stage_body STAGE — run one stage in a subshell (errexit re-enabled inside: callers capture rc).
stage_body() {
  (
    set -euo pipefail
    # shellcheck source=/dev/null
    source "$STAGES_DIR/$1.sh"
    if declare -F stage_applies >/dev/null && ! stage_applies; then
      log "stage $1 does not apply to $HOST_OS-$HOST_ARCH; skipping"
      exit 0
    fi
    stage_main
  )
}

# run_stage STAGE — full output goes to $LOG_DIR/STAGE.log; the console gets start/finish lines
# (and the log tail on failure). VERBOSE=yes, or stage 95 (short ok/FAIL lines), also streams it.
run_stage() {
  local stage="$1" logf start rc stream=no
  mkdir -p "$LOG_DIR"
  logf="$LOG_DIR/$stage.log"
  if is_yes "${VERBOSE:-no}" || [ "$stage" = 95-verify ]; then stream=yes; fi
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::group::stage $stage"; fi
  log "stage $stage ($HOST_OS-$HOST_ARCH; targets: $TARGETS) → $logf"
  start=$SECONDS
  set +e
  if [ "$stream" = yes ]; then
    stage_body "$stage" 2>&1 | tee "$logf"
    rc=${PIPESTATUS[0]}
  else
    stage_body "$stage" > "$logf" 2>&1
    rc=$?
  fi
  set -e
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::endgroup::"; fi
  if [ "$rc" -ne 0 ]; then
    if [ "$stream" = no ]; then
      log "last $FAIL_TAIL_LINES lines of $logf:"
      tail -n "$FAIL_TAIL_LINES" "$logf" >&2
    fi
    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::stage $stage failed (exit $rc); full log: $logf"; fi
    die "stage $stage failed after $((SECONDS - start))s (exit $rc); full log: $logf"
  fi
  log "stage $stage done in $((SECONDS - start))s; $(free_gib "$OUT_DIR")G free"
  stamp_done "$stage"
  prune_build_trees "$stage"
  if [ "$stage" = 90-package ]; then printf '%s\n' 1 > "$preservation_epoch"; fi
}

# Validate stage names before --clean can delete anything: a typo must not wipe a build.
if [ -n "$only" ]; then stage_index "$only" >/dev/null; fi
if [ -n "$from" ]; then stage_index "$from" >/dev/null; fi
check_stage1_source "$HOST_OS" "$HOST_ARCH" "$STAGE1_SOURCE"
if is_yes "${USE_CCACHE:-auto}" && ! command -v ccache >/dev/null 2>&1; then
  die "USE_CCACHE=$USE_CCACHE but ccache is not on PATH"
fi

if [ "$clean" = yes ] && [ "$dry_run" = no ]; then
  log "cleaning $OUT_DIR"
  rm -rf "$OUT_DIR"
fi

plan=()
if [ -n "$only" ]; then
  stage_index "$only" >/dev/null
  plan=("$only")
else
  start=0
  if [ -n "$from" ]; then start="$(stage_index "$from")"; fi
  for i in "${!STAGES[@]}"; do
    s="${STAGES[$i]}"
    [ "$i" -ge "$start" ] || continue
    if [ -z "$from" ] && [ "$clean" = no ] && stamp_exists "$s"; then continue; fi
    plan+=("$s")
  done
fi

if [ "$dry_run" = yes ]; then
  [ "${#plan[@]}" -eq 0 ] || printf '%s\n' "${plan[@]}"
  exit 0
fi

if [ -n "$from" ]; then
  for s in "${plan[@]}"; do stamp_clear "$s"; done
fi

if [ "${#plan[@]}" -eq 0 ]; then
  log "nothing to do (all stages stamped; use --from or --clean)"
  exit 0
fi

log "parallelism: JOBS=$JOBS LINK_JOBS=$LINK_JOBS (cpus $(cpu_count), available memory ${MEM_GB:-unknown} GiB)"
log "compiler launcher: $(compiler_launcher | grep . || echo none)${CCACHE_DIR:+ (CCACHE_DIR=$CCACHE_DIR)}; downloads: $CACHE_DIR"
if [ "$HOST_OS" = linux ]; then log "stage 1: $STAGE1_SOURCE"; fi
for s in "${plan[@]}"; do run_stage "$s"; done
log "bundle: $BUNDLE_DIR"
