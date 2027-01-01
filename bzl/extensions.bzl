# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Module extension `toolchain`: download the host's elide-toolchain bundle."""

load("//private:bundle.bzl", "TRIPLES", "bundle_sha256", "bundle_urls", "host_platform")
load("//private:releases.bzl", "RELEASES")
load("//private:repo.bzl", "elide_toolchain_bundle", "elide_toolchain_registrations")

_bundle = tag_class(
    doc = "Select the bundle version. `sha256` ({\"<os>-<arch>\": hash}) and `urls` (templates with " +
          "{version} and {asset}) are for mirrors and releases newer than this module's releases.bzl.",
    attrs = {
        "version": attr.string(mandatory = True, doc = "Toolchain release, e.g. 2026.12.2."),
        "urls": attr.string_list(doc = "URL templates tried in order; default GitHub Releases, then the R2 mirror."),
        "sha256": attr.string_dict(doc = "SHA-256 per platform (linux-amd64, linux-arm64, darwin-arm64)."),
    },
)

def _toolchain_impl(mctx):
    root = [tag for mod in mctx.modules if mod.is_root for tag in mod.tags.bundle]
    if len(root) > 1:
        fail("toolchain.bundle: the root module may select one bundle version, got {}".format(len(root)))
    tags = root or [tag for mod in mctx.modules for tag in mod.tags.bundle][:1]
    if not tags:
        return None
    tag = tags[0]
    platform = host_platform(mctx.os.name, mctx.os.arch)
    elide_toolchain_registrations(
        name = "elide_toolchain_registrations",
        triples = TRIPLES[platform],
    )
    elide_toolchain_bundle(
        name = "elide_toolchain_bundles",
        version = tag.version,
        platform = platform,
        triples = TRIPLES[platform],
        urls = bundle_urls(tag.version, platform, tag.urls),
        sha256 = bundle_sha256(RELEASES, tag.version, platform, tag.sha256),
    )
    return mctx.extension_metadata(reproducible = True)

toolchain = module_extension(
    implementation = _toolchain_impl,
    tag_classes = {"bundle": _bundle},
    os_dependent = True,
    arch_dependent = True,
    doc = "Register the host's elide-toolchain bundle as `@elide_toolchain_bundles`.",
)
