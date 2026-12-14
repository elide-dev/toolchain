# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Analysis test: the thin_lto feature's distributed link (docs/reference.md, Bazel).

The index-only link carries -flto=thin and lld's thinlto-index-only; the final native link must
not carry -flto=thin, which would turn on the bundle's fat-LTO default and LTO-compile archive
bitcode the index step never saw.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _argv(env, mnemonic):
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]
    asserts.equals(env, 1, len(actions), "{} actions".format(mnemonic))
    if not actions:
        return []
    argv = list(actions[0].argv)
    for args in actions[0].args:
        for params in args.argv if hasattr(args, "argv") else []:
            argv.append(params)
    return argv

def _thin_lto_link_test_impl(ctx):
    env = analysistest.begin(ctx)
    index = _argv(env, "CppLTOIndexing")
    link = _argv(env, "CppLink")
    asserts.true(env, "-flto=thin" in index, "index-only link lacks -flto=thin: {}".format(index))
    asserts.true(
        env,
        len([a for a in index if a.startswith("-Wl,-plugin-opt,thinlto-index-only")]) == 1,
        "index-only link lacks thinlto-index-only: {}".format(index),
    )
    asserts.false(env, "-flto=thin" in link, "final native link carries -flto=thin: {}".format(link))
    asserts.false(
        env,
        len([a for a in link if "thinlto-index-only" in a or "fat-lto-objects" in a]) > 0,
        "final native link has LTO options: {}".format(link),
    )
    return analysistest.end(env)

thin_lto_link_test = analysistest.make(_thin_lto_link_test_impl)
