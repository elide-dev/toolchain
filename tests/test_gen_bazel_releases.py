# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Generate bzl/private/releases.bzl from release .sha256 assets and resolve bundles from it."""
import importlib.util
from pathlib import Path
import re
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'scripts/gen-bazel-releases.py'
SPEC = importlib.util.spec_from_file_location('gen_bazel_releases', SCRIPT)
GEN = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(GEN)

SHA = {
    'linux-amd64': '0bd933db8c151df18629508f4a3281284ff5db5134c47dc2954292a3cea76289',
    'linux-arm64': '1' * 64,
    'darwin-arm64': '2' * 64,
}


class StarlarkFail(Exception):
    pass


def fail(msg):
    raise StarlarkFail(msg)


def starlark(path, **env):
    """Evaluate a load()-free Starlark file whose syntax is also Python (the bzl/private helpers)."""
    scope = {'fail': fail, **env}
    exec(compile(Path(path).read_text(), str(path), 'exec'), scope)
    return scope


def write_assets(directory, version, shas, extra=()):
    for platform, sha in shas.items():
        name = f'elide-toolchain-{version}-{platform}.tar.xz'
        (directory / f'{name}.sha256').write_text(f'{sha}  {name}\n')
    for name in extra:
        (directory / name).write_text(f'{"3" * 64}  {name.removesuffix(".sha256")}\n')


class GeneratorTest(unittest.TestCase):
    def test_generates_releases_from_sha256_assets(self):
        with tempfile.TemporaryDirectory() as tmp:
            assets = Path(tmp)
            # Add-on and jar checksums ship next to the bundles; only bundles are recorded.
            write_assets(assets, '2026.12.2', SHA, extra=(
                'elide-toolchain-2026.12.2-linux-amd64-sanitizer-asan.tar.xz.sha256',
                'llvm-c-ffm-2026.12.2.jar.sha256'))
            releases = GEN.collect([assets])
            text = GEN.render(releases)
            loaded = starlark_text(text)['RELEASES']
            self.assertEqual(loaded['2026.12.2']['linux-amd64'], SHA['linux-amd64'])
            self.assertEqual(sorted(loaded['2026.12.2']), ['darwin-arm64', 'linux-amd64', 'linux-arm64'])
            self.assertTrue(text.startswith('# Copyright the Elide Toolchain contributors.\n'
                                            '# SPDX-License-Identifier: Apache-2.0 OR MIT\n'))

    def test_orders_versions_numerically_and_merges(self):
        existing = {'2026.11.10': {'linux-amd64': '4' * 64}}
        with tempfile.TemporaryDirectory() as tmp:
            write_assets(Path(tmp), '2026.11.9', {'linux-amd64': '5' * 64})
            releases = GEN.merge(existing, GEN.collect([Path(tmp)]))
        self.assertEqual(list(releases), ['2026.11.10', '2026.11.9'])
        self.assertEqual(GEN.newest(releases), '2026.11.10')

    def test_rejects_rewritten_or_malformed_hashes(self):
        with self.assertRaisesRegex(SystemExit, 'released bytes'):
            GEN.merge({'2026.12.2': {'linux-amd64': '4' * 64}}, {'2026.12.2': {'linux-amd64': '5' * 64}})
        with tempfile.TemporaryDirectory() as tmp:
            name = 'elide-toolchain-2026.12.2-linux-amd64.tar.xz'
            (Path(tmp) / f'{name}.sha256').write_text(f'nothex  {name}\n')
            with self.assertRaisesRegex(SystemExit, 'malformed'):
                GEN.collect([Path(tmp)])
            (Path(tmp) / f'{name}.sha256').write_text(f'{"6" * 64}  other.tar.xz\n')
            with self.assertRaisesRegex(SystemExit, 'names'):
                GEN.collect([Path(tmp)])

    def test_module_version_tracks_newest_release(self):
        text = '# header\nmodule(\n    name = "elide_toolchain",\n    version = "2026.12.1",\n)\n'
        self.assertIn('version = "2026.12.2"', GEN.set_module_version(text, '2026.12.2'))
        self.assertEqual(GEN.set_module_version(text, '2026.12.1'), text)

    def test_checked_in_files_are_consistent(self):
        releases = starlark(ROOT / 'bzl/private/releases.bzl')['RELEASES']
        self.assertEqual(GEN.parse_releases((ROOT / 'bzl/private/releases.bzl').read_text()), releases)
        self.assertEqual(GEN.render(releases), (ROOT / 'bzl/private/releases.bzl').read_text())
        module = (ROOT / 'bzl/MODULE.bazel').read_text()
        version = re.search(r'^module\([^)]*?version = "([^"]+)"', module, re.S | re.M).group(1)
        self.assertEqual(version, GEN.newest(releases))
        tests = (ROOT / 'bzl/tests/MODULE.bazel').read_text()
        self.assertIn(f'toolchain.bundle(version = "{version}")', tests)
        self.assertEqual(GEN.set_tests_bundle(tests, version), tests)
        self.assertEqual(sorted(releases['2026.12.2']), ['darwin-arm64', 'linux-amd64', 'linux-arm64'])
        self.assertEqual(releases['2026.12.2']['linux-amd64'], SHA['linux-amd64'])


class ResolveTest(unittest.TestCase):
    def setUp(self):
        self.bundle = starlark(ROOT / 'bzl/private/bundle.bzl')
        self.releases = {'2026.12.2': dict(SHA)}

    def test_known_version(self):
        sha = self.bundle['bundle_sha256'](self.releases, '2026.12.2', 'linux-amd64', {})
        self.assertEqual(sha, SHA['linux-amd64'])

    def test_unknown_version_fails(self):
        with self.assertRaisesRegex(StarlarkFail, 'no sha256 for elide-toolchain 2099.1.0'):
            self.bundle['bundle_sha256'](self.releases, '2099.1.0', 'linux-amd64', {})

    def test_explicit_sha256_wins_and_is_per_platform(self):
        sha = self.bundle['bundle_sha256'](self.releases, '2099.1.0', 'linux-amd64', {'linux-amd64': '7' * 64})
        self.assertEqual(sha, '7' * 64)
        with self.assertRaisesRegex(StarlarkFail, 'no sha256 for elide-toolchain 2099.1.0 linux-arm64'):
            self.bundle['bundle_sha256'](self.releases, '2099.1.0', 'linux-arm64', {'linux-amd64': '7' * 64})

    def test_explicit_sha256_must_be_a_sha256(self):
        # An empty or malformed hash would reach download_and_extract unverified (TOFU).
        for bad in ('', 'abc', '7' * 63, '7' * 65, 'A' * 64, 'g' * 64, ' ' + '7' * 63, 'sha256-' + '7' * 57):
            with self.subTest(sha256=bad):
                with self.assertRaisesRegex(StarlarkFail, 'not a SHA-256'):
                    self.bundle['bundle_sha256'](self.releases, '2026.12.2', 'linux-amd64', {'linux-amd64': bad})
        with self.assertRaisesRegex(StarlarkFail, 'not a SHA-256'):
            self.bundle['bundle_sha256']({'2026.12.2': {'linux-amd64': ''}}, '2026.12.2', 'linux-amd64', {})

    def test_urls_prefer_github_then_mirror(self):
        urls = self.bundle['bundle_urls']('2026.12.2', 'linux-amd64', [])
        asset = 'elide-toolchain-2026.12.2-linux-amd64.tar.xz'
        self.assertEqual(urls, [
            f'https://github.com/elide-dev/toolchain/releases/download/v2026.12.2/{asset}',
            f'https://static.elideusercontent.com/toolchain/2026.12.2/{asset}',
        ])
        self.assertEqual(self.bundle['bundle_urls']('2026.12.2', 'linux-amd64', ['https://m.example/{version}/{asset}']),
                         [f'https://m.example/2026.12.2/{asset}'])

    def test_host_platform(self):
        host = self.bundle['host_platform']
        self.assertEqual(host('linux', 'amd64'), 'linux-amd64')
        self.assertEqual(host('linux', 'x86_64'), 'linux-amd64')
        self.assertEqual(host('linux', 'aarch64'), 'linux-arm64')
        self.assertEqual(host('mac os x', 'aarch64'), 'darwin-arm64')
        with self.assertRaisesRegex(StarlarkFail, 'no elide-toolchain bundle for host'):
            host('mac os x', 'x86_64')
        with self.assertRaisesRegex(StarlarkFail, 'no elide-toolchain bundle for host'):
            host('windows 11', 'amd64')

    def test_version_newer(self):
        newer = self.bundle['version_newer']
        self.assertTrue(newer('2026.12.3', '2026.12.2'))
        self.assertTrue(newer('2026.12.10', '2026.12.9'))
        self.assertFalse(newer('2026.12.2', '2026.12.2'))
        self.assertFalse(newer('2026.11.8', '2026.12.2'))

    def test_triples(self):
        self.assertEqual(self.bundle['TRIPLES']['linux-amd64'], ['x86_64-unknown-linux-gnu', 'x86_64-unknown-linux-musl'])
        self.assertEqual(self.bundle['TRIPLES']['darwin-arm64'], ['arm64-apple-darwin'])


def starlark_text(text):
    scope = {'fail': fail}
    exec(compile(text, 'releases.bzl', 'exec'), scope)
    return scope


if __name__ == '__main__':
    unittest.main()
