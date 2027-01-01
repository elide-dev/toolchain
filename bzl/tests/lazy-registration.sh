#!/usr/bin/env bash
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Toolchain discovery must work with no bundle available.
set -euo pipefail
module=$(cd "$(dirname "$0")/.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
cat > MODULE.bazel <<MODULE
module(name = "discovery")
bazel_dep(name = "elide_toolchain")
local_path_override(module_name = "elide_toolchain", path = "$module")
tc = use_extension("@elide_toolchain//:extensions.bzl", "toolchain")
tc.bundle(
    version = "0.0.0",
    urls = ["file://$tmp/missing/{asset}"],
    sha256 = {host: "0" * 64 for host in ["linux-amd64", "linux-arm64", "darwin-arm64"]},
)
use_repo(tc, "elide_toolchain_registrations")
register_toolchains("@elide_toolchain_registrations//:all")
MODULE
cp "$module/tests/.bazelversion" .
bazelisk --output_user_root="$tmp/bazel" --batch query --output=build '@elide_toolchain_registrations//:all' > registrations
grep -E 'toolchain = ".*elide_toolchain_bundles//:.*-cc_toolchain"' registrations
