# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Exercise complete diff classification, including rename and failure boundaries."""
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/ci-changes.py'
SPEC = importlib.util.spec_from_file_location('ci_changes', SCRIPT)
CI = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CI)


class ClassificationTest(unittest.TestCase):
    def test_paths(self):
        self.assertFalse(CI.requires_full(['README.md', 'docs/design.MD']))
        self.assertFalse(CI.requires_full(['LICENSE', 'action/main.ts', '.github/workflows/on.push.yml']))
        self.assertFalse(CI.requires_full(['.clusterfuzzlite/allocator-fuzz.cc', '.clusterfuzzlite/build.sh']))
        # Bazel rules consume published bundles; they do not change what build.sh produces.
        self.assertFalse(CI.requires_full(['bzl/MODULE.bazel', 'bzl/private/repo.bzl', 'bzl/tests/hello.cc',
                                           'bzl/tests/check.sh', 'tests/test_gen_bazel_releases.py']))
        for paths in ([], ['src/elidealloc-shim/core.cc'], ['docs/tool.py'], ['README.md', 'build.sh'],
                      ['src/elide-toolchain'], ['llvm'], ['versions.env'],
                      # Only the top-level bzl/ directory is exempt, not look-alikes or other Bazel files.
                      ['bzl'], ['src/bzl/rules.bzl'], ['bzlmod/x.bzl'], ['MODULE.bazel'],
                      ['scripts/gen-manifest.py'], ['bzl/tests/hello.cc', 'src/elide-toolchain']):
            with self.subTest(paths=paths):
                self.assertTrue(CI.requires_full(paths))

    def test_safe_c_paths(self):
        # The Safe C add-on's own inputs select its job and skip the native matrix.
        only = ['safe-c', 'scripts/stages/65-safe-c.sh', 'src/safe-c/safecc', 'scripts/verify/safe-c.sh',
                'tests/fixtures/safe-c/oob.c', '.github/workflows/job.safe-c.yml', 'docs/safe-c.md',
                'tests/unit/safe-c.test.sh']
        self.assertFalse(CI.requires_full(only))
        self.assertTrue(CI.requires_safe_c(only))
        for path in only[:6]:  # not the documentation or the unit test: fast paths, no add-on build
            with self.subTest(path=path):
                self.assertFalse(CI.requires_full([path]))
                self.assertTrue(CI.requires_safe_c([path]))
        # Anything the main bundle reads still needs the native matrix, with or without Safe C paths.
        for paths in (['safe-c', 'scripts/lib/platform.sh'], ['src/safe-c/safecc', 'src/elide-toolchain'],
                      ['scripts/lib/safe-c.sh'], ['versions.env'], ['.gitmodules'], ['safe-c-other/x.c'],
                      ['src/safe-cx/a.c'], ['scripts/stages/65-safe-c.sh.orig']):
            with self.subTest(paths=paths):
                self.assertTrue(CI.requires_full(paths))
        for paths in (['README.md'], ['bzl/MODULE.bazel'], ['safe-c-other/x.c'], ['docs/safe-c.md'],
                      ['tests/unit/safe-c.test.sh'], ['scripts/components/zlib.sh'],
                      ['scripts/verify/sanitizers.sh'], ['scripts/stages/30-llvm.sh'], ['src/elide-toolchain']):
            with self.subTest(paths=paths):
                self.assertFalse(CI.requires_safe_c(paths))
        self.assertTrue(CI.requires_safe_c([]))
        # Files the Safe C job shares with the main build select both.
        for path in ('scripts/lib/safe-c.sh', 'scripts/lib/platform.sh', 'scripts/lib/cmake.sh', '.gitmodules',
                     'build.sh', 'vars.sh', 'scripts/verify/hardening.sh', 'scripts/verify/checks.sh',
                     'scripts/verify/elf.sh', 'scripts/prune-ci-caches.sh'):
            with self.subTest(path=path):
                self.assertTrue(CI.safe_c_shared(path))
                self.assertTrue(CI.requires_safe_c([path]))
                self.assertTrue(CI.requires_full([path]))

    def test_cosmo_paths(self):
        # The cosmo add-on's own inputs select its job and skip the native matrix.
        only = ['scripts/stages/66-cosmo.sh', 'scripts/verify/cosmo.sh', 'scripts/cosmo-sources.sh',
                'scripts/cosmo-members.py', 'src/cosmo/cosmocc-5.1.0.members.sha256',
                'src/cosmo/cosmocc', 'src/cosmo/clang-wrapper', 'src/patches/cosmocc/0001-x.patch',
                'tests/fixtures/cosmo/hello.c', '.github/workflows/job.cosmo.yml', 'docs/cosmo.md',
                'tests/unit/cosmo.test.sh']
        self.assertFalse(CI.requires_full(only))
        self.assertTrue(CI.requires_cosmo(only))
        self.assertFalse(CI.requires_safe_c(['src/cosmo/cosmocc']))
        # Anything the main bundle reads still needs the native matrix.
        for paths in (['src/cosmo/cosmocc', 'src/elide-toolchain'], ['scripts/lib/cosmo.sh'],
                      ['src/patches/llvm/0001-x.patch'], ['src/cosmox/a'], ['scripts/stages/66-cosmo.sh.orig']):
            with self.subTest(paths=paths):
                self.assertTrue(CI.requires_full(paths))
        for paths in (['README.md'], ['docs/cosmo.md'], ['tests/unit/cosmo.test.sh'], ['safe-c'],
                      ['src/safe-c/safecc'], ['.gitmodules']):
            with self.subTest(paths=paths):
                self.assertFalse(CI.requires_cosmo(paths))
        self.assertTrue(CI.requires_cosmo([]))
        for path in ('scripts/lib/cosmo.sh', 'scripts/lib/common.sh', 'build.sh', 'vars.sh',
                     'scripts/verify/checks.sh'):
            with self.subTest(path=path):
                self.assertTrue(CI.cosmo_shared(path))
                self.assertTrue(CI.requires_cosmo([path]))

    def test_cosmo_pins(self):
        before = b'A=1\nCOSMOCC_VERSION=5.1.0\nCOSMO_GCC_REV=aaa\nCOSMOPOLITAN_REV=b\nSAFE_C_REV=c\nB=2\n'
        self.assertEqual(CI.cosmo_pins(before),
                         [b'COSMOCC_VERSION=5.1.0\n', b'COSMO_GCC_REV=aaa\n', b'COSMOPOLITAN_REV=b\n'])
        self.assertEqual(CI.without_addon_pins(before), b'A=1\nB=2\n')
        # Only whole assignments of those prefixes; COSMOS_* or a comment is not one.
        self.assertEqual(CI.cosmo_pins(b'# COSMO_X=1\nCOSMOS_X=1\nX=COSMO_Y\n'), [])

    def test_safe_c_pins(self):
        before = b'A=1\nSAFE_C_REV=aaa\nSAFE_C_BUILD_BUNDLE=2026.12.2\nB=2\n'
        self.assertEqual(CI.without_safe_c_pins(before),
                         CI.without_safe_c_pins(b'A=1\nSAFE_C_REV=bbb\nSAFE_C_BUILD_BUNDLE=2026.12.3\nB=2\n'))
        self.assertNotEqual(CI.without_safe_c_pins(before),
                            CI.without_safe_c_pins(b'A=2\nSAFE_C_REV=aaa\nSAFE_C_BUILD_BUNDLE=2026.12.2\nB=2\n'))
        self.assertEqual(CI.safe_c_pins(before), [b'SAFE_C_REV=aaa\n', b'SAFE_C_BUILD_BUNDLE=2026.12.2\n'])
        self.assertEqual(CI.safe_c_pins(b'# SAFE_C_REV=x\nX=SAFE_C_REV\n'), [])
        # Only whole SAFE_C_* assignments; a comment or another variable mentioning them is not one.
        self.assertNotEqual(CI.without_safe_c_pins(b'X=SAFE_C_REV\n'), CI.without_safe_c_pins(b'X=other\n'))

    def test_bazel_paths(self):
        for paths in ([], ['bzl/MODULE.bazel'], ['README.md', 'bzl/tests/check.sh'],
                      ['.github/workflows/job.bazel-rules.yml'], ['scripts/gen-bazel-releases.py'],
                      ['tests/test_gen_bazel_releases.py']):
            with self.subTest(paths=paths):
                self.assertTrue(CI.requires_bazel(paths))
        for paths in (['README.md'], ['src/elide-toolchain', 'build.sh'], ['bzlmod/x.bzl'], ['src/bzl/a.bzl'],
                      ['.github/workflows/on.pr.yml']):
            with self.subTest(paths=paths):
                self.assertFalse(CI.requires_bazel(paths))

    def test_real_git_history(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*args):
                return subprocess.check_output(['git', *args], cwd=root, text=True).strip()

            def commit():
                git('add', '.')
                git('-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                    '-c', 'commit.gpgsign=false', 'commit', '-qm', 'test')
                return git('rev-parse', 'HEAD')

            def classify(base, head):
                output = root / '.git' / 'classification-output'
                output.unlink(missing_ok=True)
                result = subprocess.run(
                    ['python3', str(SCRIPT)], cwd=root, capture_output=True,
                    env={**os.environ, 'DIFF_BASE': base, 'DIFF_HEAD': head,
                         'GITHUB_OUTPUT': str(output)},
                )
                return result.returncode, output.read_text() if output.exists() else ''

            git('init', '-q')
            (root / 'code.py').write_text('print("example")\n')
            initial = commit()
            (root / 'code.py').rename(root / 'example.md')
            renamed = commit()
            self.assertEqual(classify(initial, renamed), (0, 'full=true\nbazel=false\nsafe_c=false\ncosmo=false\n'))
            (root / 'a\nfile.md').write_text('documentation\n')
            docs = commit()
            self.assertEqual(classify(renamed, docs), (0, 'full=false\nbazel=false\nsafe_c=false\ncosmo=false\n'))
            self.assertEqual(classify(docs, docs), (0, 'full=true\nbazel=true\nsafe_c=true\ncosmo=true\n'))
            self.assertEqual(classify('0' * 40, docs), (0, 'full=true\nbazel=true\nsafe_c=true\ncosmo=true\n'))
            self.assertEqual(classify('', ''), (0, 'full=true\nbazel=true\nsafe_c=true\ncosmo=true\n'))
            (root / 'native.c').write_text('int main(void) { return 0; }\n')
            native = commit()
            (root / 'native.c').write_text('// Copyright the Elide Toolchain contributors.\n'
                                         '// SPDX-License-Identifier: Apache-2.0 OR MIT\n'
                                         'int main(void) { return 0; }\n')
            notice = commit()
            self.assertEqual(classify(native, notice), (0, 'full=false\nbazel=false\nsafe_c=false\ncosmo=false\n'))
            (root / 'native.c').write_text((root / 'native.c').read_text().replace('return 0', 'return 1'))
            changed = commit()
            self.assertEqual(classify(notice, changed), (0, 'full=true\nbazel=false\nsafe_c=false\ncosmo=false\n'))
            (root / 'native.c').chmod(0o755)
            mode = commit()
            self.assertEqual(classify(changed, mode), (0, 'full=true\nbazel=false\nsafe_c=false\ncosmo=false\n'))
            (root / 'bzl').mkdir()
            (root / 'bzl' / 'MODULE.bazel').write_text('module(name = "x")\n')
            rules = commit()
            self.assertEqual(classify(mode, rules), (0, 'full=false\nbazel=true\nsafe_c=false\ncosmo=false\n'))
            # A Safe C pin move: the gitlink and its SAFE_C_* pins in versions.env, nothing else.
            (root / 'versions.env').write_text('LLVM_REV=1\nSAFE_C_REV=' + '1' * 40 + '\n')
            (root / 'safe-c').mkdir()
            git('update-index', '--add', '--cacheinfo', '160000,' + '1' * 40 + ',safe-c')
            pinned = commit()
            self.assertEqual(classify(rules, pinned), (0, 'full=true\nbazel=false\nsafe_c=true\ncosmo=true\n'))
            (root / 'versions.env').write_text('LLVM_REV=1\nSAFE_C_REV=' + '2' * 40 + '\n')
            git('update-index', '--cacheinfo', '160000,' + '2' * 40 + ',safe-c')
            bumped = commit()
            self.assertEqual(classify(pinned, bumped), (0, 'full=false\nbazel=false\nsafe_c=true\ncosmo=false\n'))
            (root / 'versions.env').write_text('LLVM_REV=2\nSAFE_C_REV=' + '2' * 40 + '\n')
            other = commit()
            self.assertEqual(classify(bumped, other), (0, 'full=true\nbazel=false\nsafe_c=false\ncosmo=false\n'))
            # A SAFE_C_* change together with other lines: both the native matrix and the add-on.
            (root / 'versions.env').write_text('LLVM_REV=3\nSAFE_C_REV=' + '2' * 40 + '\nSAFE_C_X=1\n')
            mixed = commit()
            self.assertEqual(classify(other, mixed), (0, 'full=true\nbazel=false\nsafe_c=true\ncosmo=false\n'))
            # A shared library the stage sources, and the submodule's .gitmodules stanza.
            (root / 'scripts' / 'lib').mkdir(parents=True)
            (root / 'scripts' / 'lib' / 'safe-c.sh').write_text('safe_c_enabled() { :; }\n')
            shared = commit()
            self.assertEqual(classify(mixed, shared), (0, 'full=true\nbazel=false\nsafe_c=true\ncosmo=true\n'))
            (root / '.gitmodules').write_text('[submodule "safe-c"]\n\tpath = safe-c\n\tupdate = none\n')
            modules = commit()
            self.assertEqual(classify(shared, modules), (0, 'full=true\nbazel=false\nsafe_c=true\ncosmo=false\n'))
            # A license-notice-only change to a shared file selects neither.
            (root / 'scripts' / 'lib' / 'safe-c.sh').write_text('# Copyright the Elide Toolchain contributors.\n'
                                                              '# SPDX-License-Identifier: Apache-2.0 OR MIT\n'
                                                              'safe_c_enabled() { :; }\n')
            shared_notice = commit()
            self.assertEqual(classify(modules, shared_notice), (0, 'full=false\nbazel=false\nsafe_c=false\ncosmo=false\n'))
            (root / 'scripts' / 'lib' / 'safe-c.sh').chmod(0o755)
            shared_mode = commit()
            self.assertEqual(classify(shared_notice, shared_mode), (0, 'full=true\nbazel=false\nsafe_c=true\ncosmo=true\n'))
            # A cosmo pin move: only COSMO*_ lines of versions.env.
            (root / 'versions.env').write_text('LLVM_REV=3\nSAFE_C_REV=' + '2' * 40 + '\nSAFE_C_X=1\nCOSMOCC_VERSION=1\n')
            cosmo_pin = commit()
            self.assertEqual(classify(shared_mode, cosmo_pin), (0, 'full=false\nbazel=false\nsafe_c=false\ncosmo=true\n'))
            (root / 'src' / 'cosmo').mkdir(parents=True)
            (root / 'src' / 'cosmo' / 'cosmocc').write_text('#!/bin/sh\n')
            cosmo_own = commit()
            self.assertEqual(classify(cosmo_pin, cosmo_own), (0, 'full=false\nbazel=false\nsafe_c=false\ncosmo=true\n'))
            code, output = classify('missing-revision', docs)
            self.assertNotEqual(code, 0)
            self.assertEqual(output, '')


if __name__ == '__main__':
    unittest.main()
