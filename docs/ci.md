# CI and build caching

PR, main, and merge-queue workflows share fast tests, change classification, the
three-platform native build, action E2E tests, and an always-running `Gate`.
The classifier compares the complete Git diff with renames disabled. Documentation,
legal/governance files, workflow maintenance, action code (covered by its fast tests),
unit tests and repository tooling use fast validation. Native source, stage logic,
compiler flags, fixtures, pins and gitlinks require the native matrix. A source edit
that only adds/removes the exact first-party notice header does not rebuild native
code; mode changes, additions/deletions and any other code edits still do.

The license-packaging changes in this initial hygiene migration have explicit
old/new Git blob pairs in `.github/native-build-exemptions.json`. Those reviewed
metadata-only edits skip native compilation; changing either file again cannot
reuse that exemption unless the exact blob pair matches. Do not add compiler or
runtime changes to this manifest. All fast checks and the Gate still run.
Empty diffs, new branches and manual runs require full validation. Failed diff
detection fails the gate. There are no workflow-level path filters that could leave
required checks pending. Native build/E2E jobs are skipped for maintenance-only
changes, including the main push after merge. Release tags always build normally.


Fast shell/Python/action checks run on GitHub-hosted Ubuntu. Native Linux amd64,
Linux arm64, and macOS arm64 jobs use the existing `*-cipool` runners. Fork code
never executes on that pool. A native-input fork PR's Gate fails until maintainers
review and promote it to a branch in this repository for native validation.
Automated Dependabot PR events also skip native allocation and fail the native
Gate until a maintainer reviews and pushes the accepted change. Merely enabling
dependency scans must not start a fleet of expensive compiler builds. Fast checks
also validate submodule pins before native jobs can start.
Do not change this to `pull_request_target` plus a PR checkout. Same-repository
write access is therefore a trust boundary; persistent runners need operational
isolation and routine rebuilding, especially for releases.

The Bazel rules job (`job.bazel-rules.yml`) runs on every main push, and on PRs and in
the merge queue when the classifier's `bazel` output selects it (`bzl/`, the job's
workflow, `scripts/gen-bazel-releases.py` and its test): `bazel test //...` in `bzl/tests` against the newest published bundle, on
GitHub-hosted linux-amd64 and linux-arm64 runners and, for same-repository non-Dependabot
code only, on the darwin pool. It needs no native build, so `bzl/` is a maintenance-only
path for the classifier. The Gate requires the job to succeed, or to be skipped when it
was not selected. Details:
[Bazel](bazel.md).

When a PR, merge queue or main build selects both a native bundle and an add-on,
the add-on job waits for the bundle, uses its exact version and verifies the pair
from the same run. A failed build or missing version blocks the pair. Standalone
add-on checks use the pinned release when the native matrix is skipped.

The Safe C add-on job (`job.safe-c.yml`) builds and verifies `…-safe-c.tar.xz` on the three
pools when the classifier's `safe_c` output selects it (its stage, front-end, verify files, the
`safe-c` gitlink, `SAFE_C_*` pins and the files they share with the main build), on main pushes
that change those, and on releases, where publication waits for it. It builds from pinned sources,
so other native changes do not select it. Its own paths alone skip the native matrix. Outside
releases its caches use the scopes above with a `-safe-c` suffix.
Details: [Safe C add-on](safe-c.md).

The cosmo add-on job (`job.cosmo.yml`) repackages and verifies `…-cosmo.tar.xz` on the same three
pools when the classifier's `cosmo` output selects it (stage 66, `src/cosmo/`,
`src/patches/cosmocc/`, its fixtures, verify and sources scripts, its job, `COSMO*_` pins in
`versions.env`, and the shared `build.sh`, `vars.sh`, `scripts/lib/`, `verify/checks.sh`), on main
pushes that change those, and on releases, where publication waits for it. Standalone checks use `COSMO_PAIR_BUNDLE`. Linux amd64 also
fetches every pinned corresponding source and uploads them for paired builds as
`…-cosmo-sources.tar.xz`. Its own paths alone skip the native matrix; its download cache uses a
`-cosmo` scope suffix. Details: [Cosmo add-on](cosmo.md).

Main and release builds include the sanitizer add-ons (asan, tsan, msan) and the cfi
add-on; PR builds omit them. Releases
also run fast checks before building, and require action E2E success before
publication. Superseded PR runs are cancelled; main runs are not.

## Cache policy

`actions/checkout` cleans workspace output; `build.sh --clean` additionally clears
stage output explicitly. Local stage stamps are resume hints, not build cache keys.
CI never restores a stamped stage tree or a packaged bundle as evidence of a build.

Downloads and ccache live outside the workspace under
`$HOME/.cache/elide-toolchain/v2/<scope>/<os>-<arch>/`. Scope is `main`, `release`,
or `review-<PR number or run ID>`. Main and release builds do not consume review
object caches. These directory names prevent accidental cross-use, but they are
not a security boundary against code with access to the runner's filesystem.
Administrators should expire inactive review directories on idle runners according
to available disk capacity; jobs must not delete caches that another build uses.

Downloads are checked against pinned SHA-256 values on every use. ccache checks
compiler content, source/header inputs, and frontend/sanitizer generators. LLVM
PCH is disabled when using a compiler launcher, avoiding relaxed PCH validation.
The default object-cache limit is 50 GiB per scope; `CCACHE_MAXSIZE` overrides it.
No shared writable remote cache or permissive restore prefix is introduced.

After a build, inspect verbose ccache statistics for direct/preprocessed hits,
misses, and uncacheable reasons. Full stage logs are retained for 14 days even on
failure. [Recorded build timings](notes/build-timings.md) explain the measured PCH
fix. Keep timing comparisons tied to source revision, platform, and warm/cold state.
For unexplained stale results, rerun with `USE_CCACHE=no` and clean stage output;
never mask a correctness issue by weakening validation.

## Repository checks and protection

`Repository hygiene` checks local documentation links, root license metadata,
immutable workflow action pins, first-party SPDX notices, actionlint, and
synchronized submodule pins. On pull requests and merge groups it checks each new
non-merge commit for a DCO trailer matching its author or committer. Historical
commits outside that range are not retroactively certified.
Unit tests run ShellCheck and TypeScript checking, test the CLI/build helpers and
setup action, and rebuild the committed action bundle to detect stale output.
The Bun build resolves `__dirname` at runtime through Node's `import.meta.dirname`
instead of embedding the builder's absolute dependency path.
Dependency review rejects newly introduced high/critical known vulnerabilities;
Dependabot checks Actions daily and Bun/submodules weekly. Native shell-managed
inputs still require manual advisory review.

Scorecard runs on main, weekly, and manually. It publishes results and retains JSON
for 90 days with job-scoped OIDC permission. CodeQL is not configured, matching
Myna's current policy. These checks are not comprehensive C/C++ static analysis.

`.github/rulesets/main.json` and `tags.json` are proposed settings, not proof that
GitHub has applied them. The main rules require signed commits, linear history,
one independent approval of the final push, CODEOWNERS review, resolved threads, and
`Gate`, `Repository hygiene`, and `Dependency review` on up-to-date branches.
Version tags cannot be updated or deleted. Multiple-reviewer requirements are
intentionally omitted. Apply the rules only after these check
names have been emitted successfully, so required checks cannot deadlock adoption.
No workflow receives an administrator token. After reviewing these definitions and
confirming the required checks exist, administrators can create them using:

```sh
gh api --method POST repos/elide-dev/toolchain/rulesets --input .github/rulesets/main.json
gh api --method POST repos/elide-dev/toolchain/rulesets --input .github/rulesets/tags.json
gh api repos/elide-dev/toolchain/rulesets
```

These commands create new rulesets; inspect existing rules first and use `PUT` with
the existing ID when updating. Read back each ruleset and verify its enforcement,
required check names, and lack of bypass actors. See [OpenSSF evidence](openssf.md).
