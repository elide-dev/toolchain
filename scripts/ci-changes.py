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
# alone they skip the native matrix. scripts/lib/safe-c.sh is not one: stages 00 and 90 read it.
SAFE_C_FILES = {'safe-c', 'scripts/stages/65-safe-c.sh', 'scripts/verify/safe-c.sh',
                '.github/workflows/job.safe-c.yml'}
SAFE_C_PREFIXES = ('src/safe-c/', 'tests/fixtures/safe-c/')
SAFE_C_PIN = re.compile(rb'^SAFE_C_[A-Z0-9_]*=[^\n]*\n?', re.M)


def safe_c_path(path):
    return path in SAFE_C_FILES or path.startswith(SAFE_C_PREFIXES)


def without_safe_c_pins(content):
    """versions.env without its SAFE_C_* assignments (read by stage 65 and the safe-c job only)."""
    return SAFE_C_PIN.sub(b'', content)


def requires_safe_c(paths):
    """Path-only: an empty or unknown diff runs the job."""
    return not paths or any(safe_c_path(path) for path in paths)


def requires_full(paths):
    """Path-only conservative classifier, before exact-content checks."""
    return not paths or any(not fast_path(path) and not safe_c_path(path) for path in paths)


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
    """(native, safe_c): whether the main native matrix and the Safe C job are required."""
    paths = changed(base, head)
    if not paths:
        return True, True
    # Exact reviewed packaging-only changes are recorded by old/new blob IDs.
    # They cannot exempt another revision of either file or any native code change.
    manifest = Path(__file__).resolve().parents[1] / '.github/native-build-exemptions.json'
    exemptions = json.loads(manifest.read_text()) if manifest.exists() else []
    native = []
    safe_c = False
    for path in paths:
        if safe_c_path(path):
            safe_c = True
            continue
        if fast_path(path):
            continue
        old, new = entry(base, path), entry(head, path)
        if old and new and old[0] == new[0] and old[0] in {'100644', '100755'}:
            before, after = git('cat-file', 'blob', old[2]), git('cat-file', 'blob', new[2])
            if without_notice(before) == without_notice(after):
                continue
            # A Safe C pin move edits only SAFE_C_* lines of versions.env.
            if path == 'versions.env' and without_safe_c_pins(before) == without_safe_c_pins(after):
                safe_c = True
                continue
            if any(e['path'] == path and e['before'] == old[2] and e['after'] == new[2]
                   for e in exemptions):
                continue
        native.append(path)
    if native:
        print('Native inputs changed: ' + ', '.join(native))
    return bool(native), safe_c


def main():
    base, head = os.environ.get('DIFF_BASE', ''), os.environ.get('DIFF_HEAD', '')
    full = bazel = safe_c = True
    if base and head and set(base) != {'0'}:
        full, safe_c = classify(base, head)
        bazel = requires_bazel(changed(base, head))
    with open(os.environ['GITHUB_OUTPUT'], 'a') as output:
        output.write(f'full={str(full).lower()}\n')
        output.write(f'bazel={str(bazel).lower()}\n')
        output.write(f'safe_c={str(safe_c).lower()}\n')
    print('Full native validation required' if full else 'Maintenance-only change: fast tests, hygiene and Gate remain active')
    print('Bazel rules job selected' if bazel else 'Bazel rules unchanged: job skipped on PRs and in the merge queue')
    print('Safe C add-on job selected' if safe_c else 'Safe C add-on unchanged: job skipped on PRs and in the merge queue')


if __name__ == '__main__':
    main()
