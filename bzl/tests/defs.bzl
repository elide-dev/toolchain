# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Build a target for one of @elide_toolchain//platforms, so one `bazel test` covers every triple."""

def _platform_transition_impl(_settings, attr):
    return {"//command_line_option:platforms": [str(attr.platform)]}

_platform_transition = transition(
    implementation = _platform_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

def _for_platform_impl(ctx):
    files = depset(transitive = [t[DefaultInfo].files for t in ctx.attr.srcs])
    return [DefaultInfo(files = files, runfiles = ctx.runfiles(transitive_files = files))]

for_platform = rule(
    implementation = _for_platform_impl,
    doc = "The default outputs of `srcs`, built for `platform`.",
    attrs = {
        "srcs": attr.label_list(cfg = _platform_transition, mandatory = True),
        "platform": attr.label(mandatory = True),
    },
)
