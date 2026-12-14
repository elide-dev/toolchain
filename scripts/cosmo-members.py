#!/usr/bin/env python3
# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""The per-member content manifest of the pinned cosmocc zip (docs/cosmo.md).

  scripts/cosmo-members.py ZIP                  print `<path> <sha256>` for every regular file, sorted
  scripts/cosmo-members.py --check MANIFEST DIR fail unless DIR's regular files match MANIFEST exactly

Stage 66 runs --check on the extracted zip after its sha256 passes. When upstream replaces the asset,
download the new zip and diff `scripts/cosmo-members.py NEW.zip` against the committed manifest to
see exactly which members changed (modes and timestamps are not part of the manifest).
"""
import hashlib
import os
import stat
import sys
import zipfile


def digest(stream):
    h = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1 << 20), b''):
        h.update(chunk)
    return h.hexdigest()


def zip_members(path):
    out = {}
    with zipfile.ZipFile(path) as z:
        for info in z.infolist():
            mode = info.external_attr >> 16
            if info.is_dir() or (mode and not stat.S_ISREG(mode)):
                continue
            with z.open(info) as f:
                out[info.filename] = digest(f)
    return out


def tree_members(root):
    out = {}
    for d, dirs, files in os.walk(root):
        dirs.sort()
        for name in files:
            p = os.path.join(d, name)
            if os.path.islink(p) or not os.path.isfile(p):
                continue
            with open(p, 'rb') as f:
                out[os.path.relpath(p, root).replace(os.sep, '/')] = digest(f)
    return out


def read_manifest(path):
    out = {}
    with open(path) as f:
        for line in f:
            if line.strip():
                name, sha = line.rstrip('\n').rsplit(' ', 1)
                out[name] = sha
    return out


def main(argv):
    if len(argv) == 2 and argv[1] != '--check':
        for name, sha in sorted(zip_members(argv[1]).items()):
            print(f'{name} {sha}')
        return 0
    if len(argv) == 4 and argv[1] == '--check':
        want, have = read_manifest(argv[2]), tree_members(argv[3])
        bad = [f'missing {n}' for n in sorted(want.keys() - have.keys())]
        bad += [f'unexpected {n}' for n in sorted(have.keys() - want.keys())]
        bad += [f'changed {n}' for n in sorted(want.keys() & have.keys()) if want[n] != have[n]]
        if bad:
            print(f'{len(bad)} member(s) differ from {argv[2]}:', file=sys.stderr)
            print('\n'.join(f'  {b}' for b in bad[:50]), file=sys.stderr)
            return 1
        print(f'{len(want)} members match {os.path.basename(argv[2])}')
        return 0
    print(__doc__.strip().split('\n\n')[1], file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
