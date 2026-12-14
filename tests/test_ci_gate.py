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
    def test_workflow_gates(self):
        success = {name: {'result': 'success'} for name in ('changes', 'unit', 'bazel', 'build', 'e2e')}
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
        for workflow in ('on.pr.yml', 'on.push.yml', 'on.queue.yml'):
            text = (ROOT / '.github/workflows' / workflow).read_text()
            gate = text.split('  gate:\n', 1)[1]
            script = textwrap.dedent(gate.split('        run: |\n', 1)[1])
            for full, fork, bazel, results, expected in cases:
                with self.subTest(workflow=workflow, full=full, fork=fork, bazel=bazel, results=results):
                    result = subprocess.run(
                        ['bash', '-e', '-c', script], capture_output=True,
                        env={**os.environ, 'FULL': full, 'REVIEW_REQUIRED': fork, 'BAZEL': bazel,
                             'RESULTS': json.dumps(results)},
                    )
                    self.assertEqual(result.returncode == 0, expected, result.stderr.decode())


if __name__ == '__main__':
    unittest.main()
