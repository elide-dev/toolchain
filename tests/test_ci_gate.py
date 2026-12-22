# Copyright the Elide Toolchain contributors.
# SPDX-License-Identifier: Apache-2.0 OR MIT
"""Execute each workflow's actual gate with failure, skip, and cancellation inputs."""
import json
import os
from pathlib import Path
import subprocess
import textwrap
import unittest

ROOT = Path(__file__).resolve().parents[1]


class GateTest(unittest.TestCase):
    def test_addon_version_pairing(self):
        workflows = ROOT / '.github/workflows'
        build = (workflows / 'job.build.yml').read_text()
        self.assertIn('version: ${{ steps.version.outputs.version }}', build)
        self.assertIn('value: ${{ jobs.build.outputs.version }}', build)

        def version(job, supplied):
            step = job.split('      - name: "Setup: Version"\n', 1)[1]
            script = textwrap.dedent(step.split('        run: |\n', 1)[1].split('\n      - name:', 1)[0])
            output = subprocess.check_output(
                ['bash', '-e', '-c', script], cwd=ROOT, text=True,
                env={**os.environ, 'INPUT_VERSION': supplied, 'GITHUB_OUTPUT': '/dev/stdout'})
            return output.strip().split('=', 1)[1]

        dev = version(build, '')
        self.assertIn('-dev.', dev)
        for addon, pin in (('cosmo', 'COSMO_PAIR_BUNDLE'), ('safe-c', 'SAFE_C_BUILD_BUNDLE')):
            job = (workflows / f'job.{addon}.yml').read_text()
            with self.subTest(addon=addon):
                self.assertEqual(version(job, dev), dev)
                self.assertEqual(version(job, 'v2026.10.1'), '2026.10.1')
                fallback = subprocess.check_output(
                    ['bash', '-ec', f'. ./versions.env && echo "${pin}"'], cwd=ROOT, text=True)
                self.assertEqual(version(job, ''), fallback.strip())
                self.assertIn('test -s "$bundle.sha256"', job)
            for workflow in ('on.pr.yml', 'on.push.yml', 'on.queue.yml'):
                text = (workflows / workflow).read_text()
                caller = text.split(f'  {addon}:\n', 1)[1].split('\n  gate:', 1)[0].split('\n  cosmo:', 1)[0]
                with self.subTest(workflow=workflow, addon=addon):
                    self.assertIn('needs: [changes, unit, build]', caller)
                    self.assertIn("needs.build.result == 'skipped' || needs.build.outputs.version != ''", caller)
                    self.assertIn("version: ${{ needs.build.outputs.version || '' }}", caller)

    def test_workflow_gates(self):
        success = {name: {'result': 'success'} for name in ('changes', 'unit', 'bazel', 'safe-c', 'cosmo', 'build', 'e2e')}
        docs = {**success, 'build': {'result': 'skipped'}, 'e2e': {'result': 'skipped'}}
        # (FULL, REVIEW_REQUIRED, BAZEL output, needs results, gate passes)
        cases = [('true', 'false', 'true', success, True), ('false', 'false', 'true', docs, True),
                 ('false', 'true', 'true', docs, True), ('true', 'true', 'true', docs, False),
                 ('true', 'false', 'true', docs, False), ('false', 'false', 'true', success, False)]
        for full, results in (('true', success), ('false', docs)):
            for job in results:
                for state in ('failure', 'cancelled'):
                    cases.append((full, 'false', 'true', {**results, job: {'result': state}}, False))
            # The Bazel job may be skipped only when the classifier did not select it, and a
            # run that was not required must still not fail.
            skipped = {**results, 'bazel': {'result': 'skipped'}}
            cases += [(full, 'false', 'false', skipped, True), (full, 'false', 'true', skipped, False),
                      (full, 'false', 'false', results, True),
                      (full, 'false', 'false', {**results, 'bazel': {'result': 'failure'}}, False)]
            # The same for the Safe C add-on job and its SAFE_C_WANTED selection (last field).
            skipped = {**results, 'safe-c': {'result': 'skipped'}}
            cases += [(full, 'false', 'true', skipped, True, 'false'), (full, 'false', 'true', skipped, False, 'true'),
                      (full, 'false', 'true', results, True, 'false'),
                      (full, 'false', 'true', {**results, 'safe-c': {'result': 'failure'}}, False, 'false'),
                      (full, 'false', 'true', {**results, 'safe-c': {'result': 'cancelled'}}, False, 'true')]
            # And the cosmo add-on job with its COSMO_WANTED selection (seventh field).
            skipped = {**results, 'cosmo': {'result': 'skipped'}}
            cases += [(full, 'false', 'true', skipped, True, 'true', 'false'),
                      (full, 'false', 'true', skipped, False, 'true', 'true'),
                      (full, 'false', 'true', results, True, 'true', 'false'),
                      (full, 'false', 'true', {**results, 'cosmo': {'result': 'failure'}}, False, 'true', 'false'),
                      (full, 'false', 'true', {**results, 'cosmo': {'result': 'cancelled'}}, False, 'true', 'true')]
        for workflow in ('on.pr.yml', 'on.push.yml', 'on.queue.yml'):
            text = (ROOT / '.github/workflows' / workflow).read_text()
            gate = text.split('  gate:\n', 1)[1]
            script = textwrap.dedent(gate.split('        run: |\n', 1)[1])
            for full, fork, bazel, results, expected, *rest in cases:
                safe_c = rest[0] if rest else 'true'
                cosmo = rest[1] if len(rest) > 1 else 'true'
                with self.subTest(workflow=workflow, full=full, fork=fork, bazel=bazel, safe_c=safe_c,
                                  cosmo=cosmo, results=results):
                    result = subprocess.run(
                        ['bash', '-e', '-c', script], capture_output=True,
                        env={**os.environ, 'FULL': full, 'REVIEW_REQUIRED': fork, 'BAZEL': bazel,
                             'SAFE_C_WANTED': safe_c, 'COSMO_WANTED': cosmo, 'RESULTS': json.dumps(results)},
                    )
                    self.assertEqual(result.returncode == 0, expected, result.stderr.decode())

    def test_safe_c_selected_only_by_its_inputs(self):
        # The add-on builds from pinned sources, so a native change (full) must not select it on
        # any event: the job condition and the gate's SAFE_C_WANTED read only the safe_c output.
        for workflow in ('on.pr.yml', 'on.push.yml', 'on.queue.yml'):
            text = (ROOT / '.github/workflows' / workflow).read_text()
            job = text.split('  safe-c:\n', 1)[1].split('\n  gate:\n', 1)[0]
            condition = next(line for line in job.splitlines() if line.strip().startswith('if:'))
            with self.subTest(workflow=workflow):
                self.assertIn("needs.changes.outputs.safe_c == 'true'", condition)
                self.assertNotIn('outputs.full', condition)
                self.assertIn('SAFE_C_WANTED: ${{ needs.changes.outputs.safe_c }}\n', text)

    def test_cosmo_selected_only_by_its_inputs(self):
        # Like Safe C: the add-on repackages pinned binaries, so a native change (full) must not
        # select it; the job condition and the gate's COSMO_WANTED read only the cosmo output.
        for workflow in ('on.pr.yml', 'on.push.yml', 'on.queue.yml'):
            text = (ROOT / '.github/workflows' / workflow).read_text()
            job = text.split('  cosmo:\n', 1)[1].split('\n  gate:\n', 1)[0]
            condition = next(line for line in job.splitlines() if line.strip().startswith('if:'))
            with self.subTest(workflow=workflow):
                self.assertIn("needs.changes.outputs.cosmo == 'true'", condition)
                self.assertNotIn('outputs.full', condition)
                self.assertIn('COSMO_WANTED: ${{ needs.changes.outputs.cosmo }}\n', text)
                self.assertIn('uses: ./.github/workflows/job.cosmo.yml', job)


if __name__ == '__main__':
    unittest.main()
