#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
set -uo pipefail
ROOT_DIR="${ROOT_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}"
# shellcheck source=tests/lib/assert.sh
source "$ROOT_DIR/tests/lib/assert.sh"

T="$(mktemp -d)"
STAGES="00-sources 10-llvm-stage1 20-libc-gnu 21-libc-musl 30-runtimes 31-sanitizer-runtimes 35-mimalloc 36-llvm-deps 40-llvm-stage2 45-propeller 50-components 55-rust 56-build-tools 57-flang 60-sanitizer-addons 65-safe-c 66-cosmo 90-package 95-verify"
mkdir -p "$T/stages"
for s in $STAGES; do
  cat > "$T/stages/$s.sh" <<EOF
stage_main() {
  echo "noisy-output-$s"
  [ "\${FAIL_STAGE:-}" = "$s" ] && return 1
  echo "$s \$TARGETS" >> "\$ELIDE_TEST_LOG"
}
EOF
done
# shellcheck disable=SC2016
echo 'stage_applies() { [ "$HOST_OS" = darwin ]; }' >> "$T/stages/20-libc-gnu.sh"

run() { # run build.sh with stub stages; log goes to $T/log
  : > "$T/log"
  env ELIDE_STAGES_DIR="$T/stages" ELIDE_OUT_DIR="$T/out" ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 \
      ELIDE_TEST_LOG="$T/log" "$ROOT_DIR/build.sh" "$@" >/dev/null 2>&1
}
ran() { awk '{print $1}' "$T/log" | xargs; }

run;                       assert_eq "$(ran)" "00-sources 10-llvm-stage1 21-libc-musl 30-runtimes 31-sanitizer-runtimes 35-mimalloc 36-llvm-deps 40-llvm-stage2 45-propeller 50-components 55-rust 56-build-tools 57-flang 60-sanitizer-addons 65-safe-c 66-cosmo 90-package 95-verify" "full run (20 skipped by stage_applies)"
assert_file "$T/out/stamps/95-verify.done"
assert_file "$T/out/stamps/20-libc-gnu.done"
run;                       assert_eq "$(ran)" "" "second run is a no-op"
assert_file "$T/out/stamps/.debug-generation-v3"
rm "$T/out/stamps/.debug-generation-v3"
run --dry-run;              assert_eq "$(ran)" "" "legacy-cache dry run executes nothing"
assert_fails test -f "$T/out/stamps/.debug-generation-v3"
run;                       assert_eq "$(ran)" "10-llvm-stage1 21-libc-musl 30-runtimes 31-sanitizer-runtimes 35-mimalloc 36-llvm-deps 40-llvm-stage2 45-propeller 50-components 55-rust 56-build-tools 57-flang 60-sanitizer-addons 65-safe-c 66-cosmo 90-package 95-verify" "old stripped-output stamps cannot certify debug generation"
run;                       assert_eq "$(ran)" "" "preservation-aware cache is reusable"
run --from 50-components;  assert_eq "$(ran)" "50-components 55-rust 56-build-tools 57-flang 60-sanitizer-addons 65-safe-c 66-cosmo 90-package 95-verify" "--from"
run --only 30-runtimes;    assert_eq "$(ran)" "30-runtimes" "--only"
run --dry-run --from 90-package; assert_eq "$(ran)" "" "--dry-run executes nothing"

# --from invalidates later stamps, so a failure mid-way leaves them to be rerun
FAIL_STAGE=90-package run --from 50-components; status=$?
assert_eq "$status" 1 "failing stage fails the build"
assert_fails test -f "$T/out/stamps/95-verify.done"
assert_fails test -f "$T/out/stamps/90-package.done"
run;                       assert_eq "$(ran)" "90-package 95-verify" "resume after failure"

run --only 50-components --targets x86_64-unknown-linux-gnu
assert_eq "$(cat "$T/log")" "50-components x86_64-unknown-linux-gnu" "--targets narrows TARGETS"
run --targets aarch64-unknown-linux-gnu; assert_eq "$?" 1 "foreign target rejected"
run --only 99-nope;        assert_eq "$?" 1 "unknown stage rejected"
run --bogus;               assert_eq "$?" 2 "unknown flag rejected"

run --clean --only 99-nope; assert_eq "$?" 1 "--clean with unknown --only stage rejected"
assert_file "$T/out/stamps/95-verify.done"
run --clean --from 99-nope; assert_eq "$?" 1 "--clean with unknown --from stage rejected"
assert_file "$T/out/stamps/95-verify.done"
run --clean --only 00-sources
assert_fails test -f "$T/out/stamps/95-verify.done"

# logging: stage output goes to out/logs/<stage>.log, not the console; failures print the log tail
console="$(env ELIDE_STAGES_DIR="$T/stages" ELIDE_OUT_DIR="$T/out" ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 \
  ELIDE_TEST_LOG="$T/log" "$ROOT_DIR/build.sh" --only 30-runtimes 2>&1)"
assert_not_contains "$console" "noisy-output-30-runtimes" "stage output kept off the console"
assert_contains "$(cat "$T/out/logs/30-runtimes.log")" "noisy-output-30-runtimes" "stage output captured in its log"
assert_contains "$console" "stage 30-runtimes done in" "console gets a completion line"
console="$(env ELIDE_STAGES_DIR="$T/stages" ELIDE_OUT_DIR="$T/out" ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 \
  ELIDE_TEST_LOG="$T/log" FAIL_STAGE=50-components "$ROOT_DIR/build.sh" --only 50-components 2>&1)"; status=$?
assert_eq "$status" 1 "failing stage still fails the build"
assert_contains "$console" "noisy-output-50-components" "failure prints the log tail"
assert_contains "$console" "stage 50-components failed" "failure is named"
console="$(env ELIDE_STAGES_DIR="$T/stages" ELIDE_OUT_DIR="$T/out" ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 \
  ELIDE_TEST_LOG="$T/log" VERBOSE=yes "$ROOT_DIR/build.sh" --only 30-runtimes 2>&1)"
assert_contains "$console" "noisy-output-30-runtimes" "VERBOSE=yes streams stage output"

# PRUNE_BUILD_TREES: dead build trees go once no later stage reads them; off by default.
cat >> "$T/stages/50-components.sh" <<'EOF'
stage_main() {
  [ -d "$BUILD_DIR/llvm-stage2" ] && echo "50-components saw-stage2" >> "$ELIDE_TEST_LOG"
  mkdir -p "$BUILD_DIR/components"
}
EOF
cat >> "$T/stages/40-llvm-stage2.sh" <<'EOF'
stage_main() { mkdir -p "$BUILD_DIR/llvm-stage2" "$BUILD_DIR/propeller" "$BUILD_DIR/runtimes"; }
EOF
run --clean
assert_file "$T/out/build/llvm-stage2"
assert_file "$T/out/build/components"
assert_contains "$(cat "$T/log")" "saw-stage2" "trees kept without PRUNE_BUILD_TREES"
PRUNE_BUILD_TREES=yes run --clean --from 40-llvm-stage2
assert_not_contains "$(cat "$T/log")" "saw-stage2" "stage-2 tree pruned after 45-propeller"
assert_fails test -e "$T/out/build"
assert_file "$T/out/stamps/95-verify.done"
console="$(env ELIDE_STAGES_DIR="$T/stages" ELIDE_OUT_DIR="$T/out" ELIDE_HOST_OS=linux ELIDE_HOST_ARCH=amd64 \
  ELIDE_TEST_LOG="$T/log" "$ROOT_DIR/build.sh" --only 30-runtimes 2>&1)"
assert_contains "$console" "G free" "completion line reports free space"
# macOS: stage 90's dsymutil reads DWARF from the object files under build/llvm.
cat >> "$T/stages/10-llvm-stage1.sh" <<'EOF'
stage_main() { mkdir -p "$BUILD_DIR/llvm"; }
EOF
env PRUNE_BUILD_TREES=yes ELIDE_STAGES_DIR="$T/stages" ELIDE_OUT_DIR="$T/out-darwin" ELIDE_HOST_OS=darwin \
  ELIDE_HOST_ARCH=arm64 ELIDE_TEST_LOG="$T/log" "$ROOT_DIR/build.sh" --clean >/dev/null 2>&1
assert_eq "$?" 0 "darwin build with pruning"
assert_file "$T/out-darwin/build/llvm"

rm -rf "$T"
finish
