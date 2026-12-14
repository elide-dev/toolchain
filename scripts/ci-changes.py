# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Select native builds from the complete diff; fast gates always run."""
import json
import os
import re
from pathlib import Path
import subprocess

FAST_FILES = {
    'LICENSE', 'LICENSE-APACHE', 'LICENSE-MIT', 'DCO', '.bestpractices.json',
    '.editorconfig', '.gitignore', 'mise.toml', 'mise.lock', 'tests/run.sh',
    'scripts/best-practices.py', 'scripts/check-dco.py', 'scripts/check-hygiene.py',
    'scripts/source-notices.py', 'scripts/ci-changes.py',
    '.clusterfuzzlite/Dockerfile', '.clusterfuzzlite/build.sh',
    '.clusterfuzzlite/project.yaml', '.clusterfuzzlite/allocator-fuzz.cc',
}
# bzl/ (Bazel rules) consumes published bundles and never changes what build.sh produces.
FAST_PREFIXES = ('.github/', 'action/', 'bzl/', 'tests/unit/', 'tools/best-practices')


def fast_path(path):
    return (path.lower().endswith('.md') or path in FAST_FILES
            or path.startswith(FAST_PREFIXES)
            or (path.startswith('tests/test_') and path.endswith('.py'))
            or path == 'tests/best-practices.test.ts')


# What the Bazel rules job (job.bazel-rules.yml) exercises. It tests published bundles, so native
# inputs alone do not select it; main pushes run it regardless.
BAZEL_FILES = {'.github/workflows/job.bazel-rules.yml', 'scripts/gen-bazel-releases.py',
               'tests/test_gen_bazel_releases.py'}


def bazel_path(path):
    return path.startswith('bzl/') or path in BAZEL_FILES


def requires_bazel(paths):
    """Path-only: an empty or unknown diff runs the job."""
    return not paths or any(bazel_path(path) for path in paths)


# The Safe C add-on (docs/safe-c.md): its job (job.safe-c.yml) builds and checks it. Stage 65 runs
# only with BUILD_SAFE_C=yes and nothing the main bundle builds or packages reads these paths, so
# alone they skip the native matrix. scripts/lib/safe-c.sh is not one (stages 00 and 90 read it):
# see SAFE_C_SHARED.
SAFE_C_FILES = {'safe-c', 'scripts/stages/65-safe-c.sh', 'scripts/verify/safe-c.sh',
                '.github/workflows/job.safe-c.yml'}
SAFE_C_PREFIXES = ('src/safe-c/', 'tests/fixtures/safe-c/')
SAFE_C_PIN = re.compile(rb'^SAFE_C_[A-Z0-9_]*=[^\n]*\n?', re.M)
# Files the Safe C job also runs that the main build shares: they select the job but never exempt the
# native matrix. Stage 65 runs through build.sh, which sources vars.sh and every scripts/lib/ file
# (env.sh); it sources verify/hardening.sh; verify/safe-c.sh uses verify/checks.sh and elf.sh; the
# job prunes caches and checks the submodule out from .gitmodules. versions.env selects it through
# its SAFE_C_* assignments (safe_c_pins). Files those only source without calling (scripts/
# components/, verify/checks-pgo.sh, verify/sanitizers.sh) stay out: a parse error there breaks the
# main build too.
SAFE_C_SHARED = {'.gitmodules', 'build.sh', 'vars.sh', 'scripts/verify/hardening.sh',
                 'scripts/verify/checks.sh', 'scripts/verify/elf.sh', 'scripts/prune-ci-caches.sh'}
SAFE_C_SHARED_PREFIXES = ('scripts/lib/',)


def safe_c_path(path):
    """The add-on's own paths: they select the Safe C job and alone skip the native matrix."""
    return path in SAFE_C_FILES or path.startswith(SAFE_C_PREFIXES)


def safe_c_shared(path):
    """Shared with the main build: selects the Safe C job without exempting the native matrix."""
    return path in SAFE_C_SHARED or path.startswith(SAFE_C_SHARED_PREFIXES)


def safe_c_pins(content):
    """versions.env's SAFE_C_* assignments."""
    return SAFE_C_PIN.findall(content)


def without_safe_c_pins(content):
    """versions.env without its SAFE_C_* assignments (read by stage 65 and the safe-c job only)."""
    return SAFE_C_PIN.sub(b'', content)


# The Cosmopolitan add-on (docs/cosmo.md): its job (job.cosmo.yml) repackages and checks it. Stage 66
# runs only with BUILD_COSMO=yes and nothing the main bundle builds or packages reads these paths,
# so alone they skip the native matrix. scripts/lib/cosmo.sh is shared (stage 90 reads it).
COSMO_FILES = {'scripts/stages/66-cosmo.sh', 'scripts/verify/cosmo.sh', 'scripts/cosmo-sources.sh',
               'scripts/cosmo-members.py',
               '.github/workflows/job.cosmo.yml'}
COSMO_PREFIXES = ('src/cosmo/', 'src/patches/cosmocc/', 'tests/fixtures/cosmo/')
COSMO_PIN = re.compile(rb'^COSMO(?:CC|POLITAN)?_[A-Z0-9_]*=[^\n]*\n?', re.M)
# Shared with the main build and run by the cosmo job: build.sh (sources vars.sh and every
# scripts/lib/ file), verify/checks.sh (cosmo.sh's pass/fail) and the cache pruner.
COSMO_SHARED = {'build.sh', 'vars.sh', 'scripts/verify/checks.sh', 'scripts/prune-ci-caches.sh'}
COSMO_SHARED_PREFIXES = ('scripts/lib/',)


def cosmo_path(path):
    """The cosmo add-on's own paths: they select its job and alone skip the native matrix."""
    return path in COSMO_FILES or path.startswith(COSMO_PREFIXES)


def cosmo_shared(path):
    """Shared with the main build: selects the cosmo job without exempting the native matrix."""
    return path in COSMO_SHARED or path.startswith(COSMO_SHARED_PREFIXES)


def cosmo_pins(content):
    """versions.env's COSMO_*, COSMOCC_* and COSMOPOLITAN_* assignments."""
    return COSMO_PIN.findall(content)


def without_addon_pins(content):
    """versions.env without the add-ons' own assignments (SAFE_C_*, COSMO*_)."""
    return COSMO_PIN.sub(b'', SAFE_C_PIN.sub(b'', content))


def requires_cosmo(paths):
    """Path-only: an empty or unknown diff runs the job (versions.env needs content: classify)."""
    return not paths or any(cosmo_path(path) or cosmo_shared(path) for path in paths)


def requires_safe_c(paths):
    """Path-only: an empty or unknown diff runs the job (versions.env needs content: classify)."""
    return not paths or any(safe_c_path(path) or safe_c_shared(path) for path in paths)


def requires_full(paths):
    """Path-only conservative classifier, before exact-content checks."""
    return not paths or any(not fast_path(path) and not safe_c_path(path) and not cosmo_path(path)
                            for path in paths)


def git(*args):
    return subprocess.check_output(['git', *args])


def entry(revision, path):
    raw = git('ls-tree', '-z', revision, '--', path)
    if not raw:
        return None
    metadata, _ = raw.split(b'\t', 1)
    mode, kind, oid = metadata.decode().split()
    return mode, kind, oid


def without_notice(content):
    lines = content.splitlines(keepends=True)
    start = 1 if content.startswith(b'#!') else 0
    for prefix in (b'# ', b'// '):
        notice = [prefix + b'Copyright the Elide Toolchain contributors.\n',
                  prefix + b'SPDX-License-Identifier: Apache-2.0 OR MIT\n']
        if lines[start:start + 2] == notice:
            del lines[start:start + 2]
            break
    return b''.join(lines)


def changed(base, head):
    return [p for p in git('diff', '--name-only', '--no-renames', '-z', base, head).decode().split('\0') if p]


def classify(base, head):
    """(native, safe_c, cosmo): whether the native matrix and each add-on job are required."""
    paths = changed(base, head)
    if not paths:
        return True, True, True
    # Exact reviewed packaging-only changes are recorded by old/new blob IDs.
    # They cannot exempt another revision of either file or any native code change.
    manifest = Path(__file__).resolve().parents[1] / '.github/native-build-exemptions.json'
    exemptions = json.loads(manifest.read_text()) if manifest.exists() else []
    native = []
    safe_c = cosmo = False
    for path in paths:
        if safe_c_path(path):
            safe_c = True
            continue
        if cosmo_path(path):
            cosmo = True
            continue
        if fast_path(path):
            continue
        old, new = entry(base, path), entry(head, path)
        if path == 'versions.env':
            # Any change to a SAFE_C_* assignment selects the job, whatever else changed.
            pins = [safe_c_pins(git('cat-file', 'blob', e[2])) if e and e[1] == 'blob' else None
                    for e in (old, new)]
            if pins[0] is None or pins[0] != pins[1]:
                safe_c = True
            # Likewise any COSMO*_ assignment selects the cosmo job.
            pins = [cosmo_pins(git('cat-file', 'blob', e[2])) if e and e[1] == 'blob' else None
                    for e in (old, new)]
            if pins[0] is None or pins[0] != pins[1]:
                cosmo = True
        if old and new and old[0] == new[0] and old[0] in {'100644', '100755'}:
            before, after = git('cat-file', 'blob', old[2]), git('cat-file', 'blob', new[2])
            if without_notice(before) == without_notice(after):
                continue
        # A shared file changed beyond its license notice: the add-on job runs too.
        if safe_c_shared(path):
            safe_c = True
        if cosmo_shared(path):
            cosmo = True
        if old and new and old[0] == new[0] and old[0] in {'100644', '100755'}:
            # An add-on pin move that edits only SAFE_C_* / COSMO*_ lines of versions.env skips the
            # native matrix.
            if path == 'versions.env' and without_addon_pins(before) == without_addon_pins(after):
                continue
            if any(e['path'] == path and e['before'] == old[2] and e['after'] == new[2]
                   for e in exemptions):
                continue
        native.append(path)
    if native:
        print('Native inputs changed: ' + ', '.join(native))
    return bool(native), safe_c, cosmo


def main():
    base, head = os.environ.get('DIFF_BASE', ''), os.environ.get('DIFF_HEAD', '')
    full = bazel = safe_c = cosmo = True
    if base and head and set(base) != {'0'}:
        full, safe_c, cosmo = classify(base, head)
        bazel = requires_bazel(changed(base, head))
    with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
        output.write(f'full={str(full).lower()}\n')
        output.write(f'bazel={str(bazel).lower()}\n')
        output.write(f'safe_c={str(safe_c).lower()}\n')
        output.write(f'cosmo={str(cosmo).lower()}\n')
    print('Full native validation required' if full else 'Maintenance-only change: fast tests, hygiene and Gate remain active')
    print('Bazel rules job selected' if bazel else 'Bazel rules unchanged: job skipped on PRs and in the merge queue')
    print('Safe C add-on job selected' if safe_c else 'Safe C add-on unchanged: job skipped on PRs and in the merge queue')
    print('Cosmo add-on job selected' if cosmo else 'Cosmo add-on unchanged: job skipped on PRs and in the merge queue')


if __name__ == '__main__':
    main()
