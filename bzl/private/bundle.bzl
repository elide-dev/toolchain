# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Pure helpers: host platform, bundle URLs and hashes.

No load() statements and only syntax shared with Python, so tests/test_gen_bazel_releases.py
evaluates this file directly.
"""

REPO = "elide-dev/toolchain"

DEFAULT_URLS = [
    "https://github.com/" + REPO + "/releases/download/v{version}/{asset}",
    "https://static.elideusercontent.com/toolchain/{version}/{asset}",
]

# Each bundle targets its own OS and architecture only.
TRIPLES = {
    "darwin-arm64": ["arm64-apple-darwin"],
    "linux-amd64": ["x86_64-unknown-linux-gnu", "x86_64-unknown-linux-musl"],
    "linux-arm64": ["aarch64-unknown-linux-gnu", "aarch64-unknown-linux-musl"],
}

_ARCH = {
    "aarch64": "arm64",
    "amd64": "amd64",
    "arm64": "arm64",
    "x86_64": "amd64",
}

def host_platform(os_name, arch):
    """Map repository_ctx.os (name, arch) to a bundle platform key such as linux-amd64."""
    name = os_name.lower()
    if name.startswith("linux"):
        os = "linux"
    elif name.startswith("mac os"):
        os = "darwin"
    else:
        os = name
    platform = os + "-" + _ARCH.get(arch.lower(), arch.lower())
    if platform not in TRIPLES:
        fail("no elide-toolchain bundle for host {} {} (bundles: {})".format(os_name, arch, ", ".join(sorted(TRIPLES))))
    return platform

def asset_name(version, platform):
    return "elide-toolchain-{}-{}.tar.xz".format(version, platform)

def bundle_urls(version, platform, urls):
    """Download URLs, tried in order: `urls` templates ({version}, {asset}) or GitHub then the R2 mirror."""
    asset = asset_name(version, platform)
    out = []
    for template in (urls or DEFAULT_URLS):
        if "{asset}" not in template:
            template = template.rstrip("/") + "/{asset}"
        out.append(template.replace("{version}", version).replace("{asset}", asset))
    return out

def _checked_sha256(sha, version, platform):
    # An empty hash would make download_and_extract skip verification.
    if len(sha) != 64 or sha.strip("0123456789abcdef") != "":
        fail("sha256 for elide-toolchain {} {} is not a SHA-256 (64 lowercase hex digits): {}".format(version, platform, repr(sha)))
    return sha

def bundle_sha256(releases, version, platform, sha256):
    """The bundle's SHA-256: explicit `sha256` ({platform: hash}) first, then releases.bzl. Never TOFU."""
    known = releases.get(version, {})
    if platform in sha256:
        return _checked_sha256(sha256[platform], version, platform)
    if platform in known:
        return _checked_sha256(known[platform], version, platform)
    fail(("no sha256 for elide-toolchain {} {}: releases.bzl does not list it; pass " +
          "toolchain.bundle(version = \"{}\", sha256 = {{\"{}\": \"<sha256>\"}}) " +
          "from the release's {}.sha256 asset").format(version, platform, version, platform, asset_name(version, platform)))
    return None

def version_key(version):
    """Comparable key of a YYYY.MM.N release version."""
    return [int(part) for part in version.split(".")]

def version_newer(version, than):
    """True when `version` is a later release than `than`."""
    return version_key(version) > version_key(than)
