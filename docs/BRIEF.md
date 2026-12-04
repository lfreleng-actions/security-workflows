<!--
SPDX-License-Identifier: Apache-2.0
SPDX-FileCopyrightText: 2026 The Linux Foundation
-->

<!-- markdownlint-disable MD013 -->

# Design Brief: Security Workflows

This document records the design decisions behind `security-workflows`:
the reusable GitHub Actions workflows that scan and audit projects for
security and supply-chain risk across the `lfreleng-actions` estate.

The immediate driver is migrating the security lanes out of
`lfit/releng-reusable-workflows`, which is being deprecated, and getting
ONAP repositories off large per-repository CLM workflows onto thin
callers.

## Why a dedicated repository

### The churn problem

`releng-reusable-workflows` demonstrates a self-sustaining maintenance
tax. Workflows in that repository reference their own siblings via
`lfit/releng-reusable-workflows/...@<sha>`, so every release spawns a
fresh round of Dependabot self-bump pull requests — six to seven per
cycle, observed identically at v0.7.4 → v0.8.1 and again at
v0.8.1 → v0.10.0. Merging them creates commits, which become the next
release, which regenerates them. Those self-references were two releases
stale at every point sampled.

The cause is the **reference form**, not co-location. GitHub supports
same-repository calls that resolve to the same commit as the caller and
therefore cannot go stale. Two spellings do this, and they behave
identically: `./.github/workflows/X.yaml`, which this brief first
recorded, and `$/.github/workflows/X.yaml`, the self-repository path
added in July 2026. `$/` is the one GitHub now recommends and the one
the callers here use; it is unavailable on GitHub Enterprise Server.

### Why splitting is not the fix for churn

Splitting a repository *removes* that escape hatch: cross-repository
references must be SHA-pinned, so a split makes coordinated change
strictly harder — release A, then bump-and-release B, with no atomic
option. Churn alone argues for co-location.

### The actual argument: cohesion

CLM is not JVM-specific. `releng-reusable-workflows` carries Node.js and
Gradle CLM callers alongside Maven: `composed-maven-nexus-iq.yaml`,
`composed-gradle-nexus-iq.yaml`, and — reaching
`reuse-sonatype-lifecycle.yaml` directly rather than through a
`composed-*` wrapper — `call-gerrit-nodejs-sonatype-lifecycle.yaml`,
which builds with `node-build-action` first (checked 2026-08 against
`main`). The Node.js caller carries no `nexus-iq` in its filename, so
searching for `composed-*-nexus-iq` alone misses it. The lane therefore
cannot live in `java-workflows` without stranding consumers. The same
holds for zizmor, Scorecard and package hardening, none of which are
tied to a language. A tool-agnostic security repository is the right
home.

### Scoping rule

Host only **standalone lanes that callers invoke directly**. Never lanes
that other repositories' reusable workflows nest into. Composition
happens at the caller.

Concretely: the SBOM and Grype jobs stay as inline jobs inside
`java-workflows`' verify lane. Moving them here would force a
cross-repository reference and reintroduce the treadmill above.

## Root cause driving the ONAP migration

ONAP CLM workflows fail with:

```text
java.lang.UnsupportedClassVersionError:
com/sonatype/insight/scan/cli/PolicyEvaluatorCli
has been compiled by a more recent version of the Java Runtime
(class file version 61.0) ... only recognizes up to 55.0
```

A single Java version drives both the Maven build (JDK 11, for older
ONAP code) and the Nexus IQ CLI 2.x (which requires Java 17). The fix is
to decouple the build JDK from the CLI runtime JDK, and to auto-detect
the build JDK per project via `build-metadata-action`.

An earlier proposal downgraded the CLI to the legacy 1.x line across
sixteen repositories. That treated the symptom; it has been abandoned.

## Lane inventory

Migrating from `lfit/releng-reusable-workflows`:

| Source | Lane | Gerrit posture |
| ------ | ---- | -------------- |
| `reuse-sonatype-lifecycle.yaml` | `sonatype-lifecycle.yaml` | Full |
| `reuse-sonarqube-cloud.yaml` | `sonarqube-cloud.yaml` | Full |
| `reuse-zizmor.yaml` | `zizmor.yaml` | Partial |
| `reuse-openssf-scorecard.yaml` | `openssf-scorecard.yaml` | None, by design |
| `reuse-package-hardening-audit.yaml` | `package-hardening-audit.yaml` | Full |
| `reuse-python-codeql.yaml` | `codeql.yaml` | Partial |
| `reuse-verify-github-actions.yaml` | `action-pin-audit.yaml` | Full |

Nine `composed-*` wrappers in the source repository (seven SonarCloud
variants, plus `composed-maven-nexus-iq.yaml` and
`composed-gradle-nexus-iq.yaml`) are **not** ported as files. Each
bundled a build with a scan, and each was a source of intra-repository
cross-references. Their behaviour folds into a `build_type` input on the
relevant lane. Net: sixteen files become seven lanes.

The lane and this repository's own Scorecard self-scan wanted the same
filename, and could not merge into one file: the self-scan is a
`push`/`schedule`/`branch_protection_rule` workflow and the lane is
`workflow_call`. The lane keeps the canonical
`openssf-scorecard.yaml`, because that is the name consumers write in
their `uses:` line, and the self-scan becomes
`openssf-scorecard-self.yaml`. The self-scan now calls the lane by
self-repository path, so the repository dogfoods what it publishes and
drops its last dependency on `lfit/releng-reusable-workflows`.

## Design decisions

### D1 — Collapse the `composed-*` matrix

Per-ecosystem wrappers become a `build_type` input. Anything more
elaborate composes at the caller.

### D2 — Resolve the `java_version` collision

In the source CLM workflow, `java_version` means the *Nexus IQ CLI
runtime* JDK. In `java-workflows` it means the *build* JDK. Align with
`java-workflows`:

- `java_version` — build JDK, auto-detected via `build-metadata-action`,
  with a caller override taking precedence.
- `iq_java_version` — Nexus IQ CLI runtime JDK, default 17.

Auto-detection is what makes the ONAP fix general: no per-repository
hardcoding of `11` across sixteen repositories.

### D3 — Failure-tolerance naming

`fail_on_build_error` becomes `build_permit_fail`, matching the house
`*_permit_fail` convention and its `NO_BLOCK_AUDIT_FAIL` escape hatch.
Semantics are preserved exactly.

### D4 — No `reuse-` filename prefix

No such prefix exists in `python-`, `go-`, `node-` or `java-workflows`.
Reusable lanes take bare descriptive names.

### D5 — Baseline on `go-workflows`

`python-workflows` is described as the reference implementation but is
the most drifted. `go-workflows` is the most current and complete:
input validation beyond Gerrit, `type: number` timeout inputs, and
`*_enabled` job toggles. Where the repositories disagree, prefer Go.

### D6 — Build-scoped egress hatch

`build_permit_egress_traffic` (boolean, default `false`) runs
harden-runner in audit mode for the build job only, leaving every other
job governed by `harden_runner_egress`. Build lanes fetch dependencies
from CDNs that are impractical to enumerate; the alternative was
dropping the entire workflow to audit.

### D7 — Pinning policy

Action pins are left to Dependabot, which applies a seven-day cooldown
to every dependency outside `lfreleng-actions`; the organisation's own
actions and reusable workflows are exempt, because their releases are
reviewed here before tagging. The `.github` allow-list coordinate is
the exception: it must be current, with no cooldown, because it gates
network access.

Always pin the **commit** SHA, never the annotated tag object. The
`.github` repository has shipped three consecutive mis-tagged releases
(v0.8.0 and v0.9.0 both pointed at commits predating the changes they
advertised), so verify allow-list content by fetching the file at the
ref rather than trusting the tag.

### D8 — Gerrit posture is per lane

`openssf-scorecard.yaml` cannot support Gerrit. This is enforced
upstream, not chosen: `ossf/scorecard-action` restricts the steps
permitted in its job to `actions/checkout`, `actions/upload-artifact`,
`github/codeql-action/upload-sarif`, `ossf/scorecard-action` and
`step-security/harden-runner`. Its publish API rejects anything else
with HTTP 400, naming the offending step. A Gerrit checkout action
cannot run there, and the same restriction is why that lane carries a
curated inline allow-list instead of the shared loader.

Scorecard also scores a repository as a whole, so a per-change scan
would not be meaningful even were it permitted.

`codeql` and `zizmor` are partial: they can scan a Gerrit change, but
their SARIF lands in GitHub code scanning, so Gerrit receives a vote
rather than inline findings.

### D9 — The zizmor lane must expose `persona` and `min-severity`

The source workflow passes neither, relying on the action's defaults.
The organisation pipeline runs `auditor` at an `informational` floor, so
a lane using defaults would silently disagree with both the ruleset PR
gate and the SARIF publisher. Both become inputs, defaulting to match
the organisation pipeline.

This matters: at a `low` floor, zizmor discards informational findings
before they reach the SARIF. A scan of `python-workflows` produced
fourteen genuine `template-injection` findings that the floor discarded,
while the organisation report showed every repository as clean.

### D10 — Third-party action dependency

`package-hardening-audit` depends on
`jordanconway/package-manager-hardening`, the only non-Linux-Foundation
action across the six lanes. Accepted: the author is a team member. The
repository may relocate, so the pin should be reviewed if the coordinate
changes.

### D11 — Split pre-scan work between `build_type` and the scan action

The seven `composed-*-sonar-cloud` variants fall into two groups, and
only one of them needs a lane-level build stage.

`build_type` covers `maven`, `gradle`, `tox` and `go`. Each runs beside
the scanner and leaves something behind that the analyser reads: compiled
bytecode for the Java analyser, a JaCoCo report, a `coverage.xml`, a
`coverage.out`.

C and C++ take the other path. Their analyser needs a compilation
database captured by SonarSource's build-wrapper, which *wraps* the build
rather than running beside it, so it belongs to the scan action's
`build_wrapper_url`. The `autotools` and `cmake` variants both piped a
script from `releng-global-jjb`'s mutable `master` branch into `bash`;
`build_wrapper_url` replaces that with an input the caller pins. Anything
else uses `prescan_script_url`, and `generic` becomes `build_type: none`.

The three are mutually exclusive, and the lane says so in `validate`
rather than letting a project build twice.

| Source variant | Replacement |
| -------------- | ----------- |
| `composed-maven-sonar-cloud.yaml` | `build_type: maven` |
| `composed-tox-sonar-cloud.yaml` | `build_type: tox` |
| `composed-go-sonar-cloud.yaml` | `build_type: go` |
| `composed-autotools-sonar-cloud.yaml` | `build_wrapper_url` |
| `composed-cmake-sonar-cloud.yaml` | `build_wrapper_url` |
| `composed-prescan-sonar-cloud.yaml` | `prescan_script_url` |
| `composed-generic-sonar-cloud.yaml` | `build_type: none` |

There was no Gradle SonarCloud variant. The lane adds `build_type:
gradle` regardless, because the Java analyser's need for bytecode does
not depend on which build tool produced it, and the CLM lane already
carries the same pair.

### Analysis backend

`analysis_mode` selects between the Sonar Scanner CLI and
`sonar-maven-plugin`. Left empty it is **derived from `build_type`**: a
Maven build is analysed with the Maven plugin, everything else with the
CLI.

The two are not interchangeable on a Maven project, and the wrong one
fails quietly. The CLI walks the workspace, so after a build it also
reads `target/generated-sources` — generated OpenAPI, MapStruct and the
like — and reports findings against code nobody wrote. The Maven plugin
instead derives module structure, compiled binaries, coverage report
paths and exclusions from the project model.

Deriving rather than defaulting to `cli` is deliberate. ONAP
`cps/ncmp-dmi-plugin` had a CLI analysis move its branch from 0 bugs to
1157 without a line of code changing, and the run still reported
success. Nothing in the caller could correct it, because the action
exposed the input and this workflow did not pass it. A default that is
wrong for the commonest Java case, on a lane whose failure mode is a
plausible-looking number rather than an error, is not a safe default.

The derivation is sound because Maven mode needs an already-built
reactor, and `build_type: maven` is exactly when this lane has built
one.

### D12 — Sonar fails on build error; CLM does not

`build_permit_fail` defaults to `false` in `sonarqube-cloud.yaml` and
`true` in `sonatype-lifecycle.yaml`. The divergence is deliberate.

A partially built workspace still yields a useful CLM result: Nexus IQ
evaluates whatever dependencies resolved. Sonar behaves differently. A
failed build leaves no bytecode and no coverage report, so the scan
succeeds and reports a project with near-zero coverage and no
bytecode-derived findings. That is worse than a failure, because the
dashboard looks healthy. The Sonar default therefore matches the sibling
repositories; the CLM lane is the exception.

### D13 — SARIF publishing keeps its own job

`zizmor-scan-action` can upload SARIF to code scanning itself, via an
`upload-sarif` input. The lane does not expose it, and instead keeps the
source workflow's two-job split: `audit` holds `contents: read`, writes
the SARIF as an artifact, and a separate `upload` job holds
`security-events: write`.

Using the action's own upload would collapse that. Every run would need
the write scope, including pull requests raised from forks, for a
publish step that only fires on default-branch pushes. The artifact hop
is the cost of keeping the audit job unprivileged.

The publish step is `continue-on-error`. A repository without code
scanning enabled, or one that has hit a quota, should not fail a run
whose audit succeeded and whose findings are already in the job summary.

### D14 — The zizmor lane reports; it does not gate

In SARIF mode zizmor exits 0 whatever it finds — the finding exit codes
only apply to its plain output mode. `zizmor-scan-action` exposes a
`sarif-file` output but no findings count, so the lane has nothing to
branch on and deliberately carries no `scan_permit_fail` input.

Making the lane gateable belongs in the action, not here: a
`findings-count` output (or a `permit_fail` input) added to
`zizmor-scan-action` would let every consumer gate, whereas parsing the
SARIF inside the lane would put language-specific logic in a workflow
that should be action calls. Tracked as a follow-up.

### D15 — Scorecard's publish rules shape the whole lane

When `publish_results` is on, the Scorecard API validates the workflow
that produced the results and rejects anything outside a narrow shape.
Every way this lane differs from its siblings traces back to that.

The scan job may only run steps from `actions/checkout`,
`actions/upload-artifact`, `github/codeql-action/upload-sarif`,
`ossf/scorecard-action` and `step-security/harden-runner`. So the shared
`harden-runner-block-action` loader cannot run there, and the scan job
carries a curated inline allow-list, widened by
`extra_allowed_endpoints` rather than by forking. The summary job has no
such restriction and uses the shared loader.

The scan job may not declare job-level `env` or `defaults`, which is why
input validation sits in its own job. That constraint turned out to be
an improvement: the checks now run before the analysis starts, so a bad
input costs seconds rather than a full scan followed by an opaque API
rejection.

The rules also reach the whole file: no top-level `env` or `defaults`,
no workflow-level write permissions, and `id-token: write` on the scan
job alone. They reach the *caller* too, which is why the example spells
them out.

The scan job's `runs-on` is a literal `ubuntu-latest`, and there is no
runner input. The API reads the label from this file as written, through
actionlint, and matches it against `^ubuntu-(latest|NN.NN)(-arm)?$`,
requiring any versioned label to be at least `22.04`; it
does not evaluate expressions. An earlier `runs_on` input, validated in
the `validate` job, therefore made every publish fail with HTTP 400
("scorecard job should have exactly 1 'Ubuntu' virtual environment")
whatever value the caller passed. `ossf/scorecard-action` reports that
rejection as a warning and exits 0, so the scan job stayed green while
no caller, this repository included, published a result. The same
verifier also rejects the larger-runner `-N-cores` labels, so a runner
input would have nothing to offer even if expressions were evaluated.
`tests/workflow-steps.sh` asserts the literal label and the permitted
step list, because a green run cannot.

Publishing through the reusable-workflow indirection works: the API
fetches the reusable workflow named in the OIDC certificate, at the ref
the caller pinned, and verifies that file rather than the caller.
`ghcr.io` is deliberately absent from the curated allow-list even though
`ossf/scorecard-action` is a Docker action; the image pull was confirmed
to succeed under that exact list, so it must not be added speculatively.

The scan job runs the analysis a second time when the first attempt
fails. harden-runner's pre hook waits about 9 s for its agent and then
lets the job continue; when DNS is slow the agent is still setting up
as `ossf/scorecard-action` starts, and its `systemctl restart docker`
kills the analysis container. Every way of making the job wait is
closed: the API rejects `run:` steps and the
`harden-runner-block-action` loader, a second harden-runner step skips
its wait because the agent is already installed, and a second job
running the scan cannot hold `id-token: write`. The API checks only
each step's `uses`, so the first attempt carries `continue-on-error`
and an identical second attempt runs only when its outcome is
`failure`. `tests/scorecard-retry-steps.sh` holds that shape. What it
does not do:

- The race cannot be forced in CI, so the retry path is reasoned from
  failed and near-miss runs, where `docker run` issued about a second
  after the Docker restart began went on to succeed. No test run
  exercises it.
- It fires on any failure of the first attempt, so a genuine failure
  runs the analysis twice.
- It does not close the window in which the job's first steps run
  before egress filtering is in place. Only a change in
  `step-security/harden-runner` can close that.

The summary job loads the full organisation allow-list, and the agent
used to exit when any one of its hosts failed to resolve. The loader
(v0.16.4 onwards) restarts the agent after a transient resolver failure,
so the summary job stays on it rather than keeping a curated list of
its own.

There is no `repository` or `ref` input. Scorecard reads
`GITHUB_REPOSITORY` and queries the GitHub API, so checking out a
different repository would change the working tree without changing what
is scored — an input that appeared to work and silently did nothing.

### D16 — CodeQL takes languages as an input, not as a hardcoded matrix

The source workflow was Python-only despite carrying machinery for
other languages, and that machinery never ran. Its matrix held one
hardcoded entry, so the Swift branches in `runs-on` and
`timeout-minutes` were unreachable: no matrix entry could select them.

`languages` becomes an input and the matrix is built from it in the
`validate` job. The matrix has to come from a job output because GitHub
evaluates `strategy.matrix` before any step runs, so it cannot be
derived inside the analysis job.

One language per job is also what makes `build_mode` and `packs`
meaningful: CodeQL accepts both only when analysing a single language
per job. `fail-fast` is off, so a language whose extraction breaks does
not discard the others' results.

`build_mode` and `runs_on` still apply to every matrix entry, so a
project mixing interpreted and compiled languages needs one call per
build mode. That composes at the caller, consistent with the rest of
the repository, and the example shows it.

`build_mode: manual` is rejected outright. It requires build steps
between `init` and `analyze`, and a reusable workflow cannot accept
caller-supplied steps; permitting it would build an empty database and
report a clean result for code that was never compiled.

### D17 — CodeQL under Gerrit analyses but does not publish

Code scanning attributes SARIF to a GitHub ref, and a Gerrit patchset is
not one. Publishing a per-change scan would file alerts against the
target branch for code that has not merged, and those alerts would
outlive an abandoned change.

The lane therefore keeps `upload` as an input defaulting to `always`,
and the Gerrit example sets `upload: 'never'`, reporting the outcome as
a Verified vote instead. Projects wanting the dashboard populated as
well deploy a second, GitHub-native caller on default-branch pushes,
which scans merged code on a real ref.

This is what D8 means by "partial" Gerrit support for this lane: the
scan runs, but the results reach Gerrit as a vote rather than as inline
findings.

### D18 — `reuse-verify-github-actions` becomes `action-pin-audit`

The source name described the mechanism ("verify GitHub Actions") rather
than the control, and was generic enough to read as any workflow check.
What the lane actually asserts is narrow: every `uses:` coordinate in the
repository resolves, and each names a commit SHA rather than a tag or a
branch. `action-pin-audit.yaml` says that, and matches the `*-audit`
precedent set by `package-hardening-audit.yaml`.

The import is otherwise faithful. The source workflow is a wrapper around
`pinned-versions-action`, itself a wrapper around the `gha-workflow-linter`
tool, and the lane keeps that structure: no logic moves into the workflow.
Only the harden-runner allow-list coordinate changed, from `ca8ce369`
(86 endpoints) to the current `bf6642f6` (195). The `pinned-versions-action`
and harden-runner pins were already current.

Three things the source workflow lacked are added, all house vocabulary
rather than new behaviour:

- **Inputs.** The source declared `workflow_call:` with none at all, and
  hardcoded `ubuntu-24.04`. It was the only lane a caller could not
  configure.
- **Gerrit support.** Full, per D8: the linter reads files from the
  checkout and reports through the job's exit status, so nothing prevents
  it scanning a patchset. Requiring the lane to own the checkout is what
  makes that possible, so the lane passes `no_checkout: 'true'` to the
  action, as the CLM and Sonar lanes do.
- **`full_scan` and `linter_version`,** which the action already exposed
  and the source workflow did not forward.

Owning the checkout has one consequence worth stating. The action checks
out `github.event.pull_request.head.sha` on pull requests, whereas a plain
`actions/checkout` takes the merge ref. The lane reproduces the head-SHA
behaviour when `ref` is empty. Auditing the merge ref would surface pins
from the base branch that the change never touched, and on a repository
mid-cleanup that turns every pull request red.

That default is qualified to same-repository audits. A caller that sets
`repository` is auditing somewhere else, where the calling pull request's
head SHA does not exist; the lane leaves `ref` empty there so
`actions/checkout` takes the target's default branch.

### D19 — The pin audit gates; it has no `*_permit_fail`

`package-hardening-audit` defaults `audit_permit_fail: true` so a project
can adopt it as a required check before reaching zero findings. This lane
deliberately offers no equivalent, and the four migrating callers all
gated already.

The reasoning differs from D14, where the zizmor lane cannot gate because
the action exposes no findings count. Here the linter's exit status is the
entire signal: suppress it and the lane produces nothing a caller can act
on, because there is no summary table or SARIF to read instead. A pin
audit that passes while findings exist is indistinguishable from one that
found nothing.

The adoption problem D19 would have solved is better handled before the
lane is deployed: running `gha-workflow-linter lint --auto-fix` locally
pins the offenders in one pass. Scope the pull-request trigger with a
`paths` filter, as both examples do, so unrelated changes are not gated
on it.

### D20 — `sonatype-lifecycle.yaml` gets a `go` `build_type`

Added after the initial port, migrating ONAP `policy-opa-pdp` off its
Jenkins `gerrit-nexus-iq-go-clm` job. That job branches on
`nexus-iq-use-cli`: the CLI branch runs `go mod tidy` then points the
Nexus IQ CLI's build analyser at `go.sum`; the REST API branch (what
`policy-opa-pdp` actually ran) instead uploads a `cyclonedx-gomod`
SBOM. Both exist only because the legacy CLI release predates native
Go SBOM support.

The lane defaults to the CLI branch (`scan_mode: cli`), where
`scan_targets` resolves to a single resolved file whenever
`build_type: go` rather than taking caller input — Go has no
equivalent of `scan_targets` for a reason. That file was `go.sum`
unconditionally when this lane shipped; D23 made it selectable and
moved the default, and `go mod tidy` now runs only on the paths that
analyse `go.sum` — `go_scan_target: sum` and `sbom` mode. The
`go.list` path still reads it, since `go list` verifies checksums
while resolving; it simply never analyses it, so tidying it there
would buy nothing. Where tidy runs,
`tidy` rather than `download` is
deliberate and matches legacy: a scan job's checkout is never
committed back, so mutating go.sum in place is safe, and a drifting
go.sum should fail the scan rather than have a `download`-only step
silently tolerate it. Neither `go mod tidy` nor the `sbom`-mode steps
below carry `continue-on-error`, unlike the Maven/Gradle build steps:
a partial Maven build still leaves resolved artefacts behind, but a
failed `tidy` or SBOM generation leaves the scan target itself stale,
missing or empty, and letting the scan proceed regardless would be a
silently-incomplete result rather than a partial one.

`scan_mode: sbom` reinstates the REST branch as an opt-in alternative,
added on request to keep parity for projects that ran it
(`policy-opa-pdp` among them), rather than only the CLI branch this
lane originally shipped with. It runs `cyclonedx-gomod` (version
pinned via `go_sbom_tool_version`) to generate a CycloneDX SBOM, looks
up Nexus IQ's internal application UUID for the resolved `publicId`
(a separate value the CLI branch never needs), and `POST`s the SBOM to
`sources/cyclonedx` — replacing the `sonatype-lifecycle-scan-action`
step entirely rather than running alongside it. That upload has no
synchronous verdict the way the CLI's build analyser does, so
`fail_on_policy_warnings`, `ignore_scanning_errors`,
`ignore_system_errors` and the `iq_cli_version`/`iq_java_version`/
`iq_java_distribution` inputs are all inert in `sbom` mode — matching
why the legacy Jenkins job never voted on its own result either. This
mode should stay the exception rather than the default: reach for
`cli` unless matching a project's pre-existing REST-branch history is
the goal.

A caller migrating off `gerrit-nexus-iq-go-clm` should therefore set
`scan_mode` explicitly rather than take the default. `policy-opa-pdp`
ran the REST branch, so its caller wants `scan_mode: 'sbom'` for the
cutover comparison; omitting the input selects `cli` and changes what
the scan evaluates with no error to say so, which invalidates the
before/after check the migration exists to make.
`examples/sonatype-lifecycle/gerrit.yaml` carries the same note beside
the input, since that is the file ONAP projects copy — while showing
`cli` in its generic Go recipe, so a project arriving without that
history does not inherit the exception. Once the comparison is done,
the migrated caller should move to `cli` as well.

The input started life as `go_scan_mode`, Go-specific in name as well
as effect. PR #38 review pointed out that nothing about it actually is
Go-specific — it resolves an application UUID and `POST`s a CycloneDX
document, which any ecosystem this lane can produce one for could
reuse — so it was renamed to `scan_mode` before merge, while it still
only had one caller and renaming cost nothing. Only the Go path drives
`sbom`, and D25 records why it stays that way: syft-generated
CycloneDX was checked against `cyclonedx-gomod` and does not replace
it, and every other build type has a CLI path that can gate on policy.

That same review surfaced that Sonatype's own guidance has moved.
Their [Go Application Analysis][go-app-analysis] page, last modified
18 Feb 2026 (checked 2026-08), no longer mentions CycloneDX or an
SBOM route for Go at all, recommends a `go.list` file from
`go list -deps` as giving "the most accurate results", and describes
`go.sum` as "supported, but may include dependencies that are not
used by the application". That is a stronger version of the argument
this section already made: the vendor has not just stopped needing
the SBOM route for Go, it has stopped recommending it entirely, which
is further reason for `sbom` to stay the exception. `go.list` has
since become the `cli`-mode default; D23 records that change and why
the migration argument raised here no longer blocks it.

[go-app-analysis]: https://help.sonatype.com/en/go-application-analysis.html

Go's toolchain version takes no caller input at all: `Setup Go` reads
the project's own `go.mod` through `go-version-file`, so the
directives in that file decide. It originally read
`build-metadata-action`'s `go_go_version` instead, for consistency
with how `java_version` is detected for Maven and Gradle, on the
reasoning that a lane carrying its own version detection duplicated
what the shared action already does. That instrument turned out to be
the wrong one — it reports the `go` directive alone, and `go.mod` has
two — so D21 records what replaced it and why the analogy with
`java_version` does not hold. `sonarqube-cloud.yaml` reaches the same
file through `go-test-action`, and layers `go_version`/
`go_version_file` inputs on top so a caller there can still override.

### D21 — Go toolchain selection reads go.mod, not build metadata

`go.mod` carries two version directives, and `toolchain` outranks
`go` where present. `actions/setup-go` v6 onwards reads both from
`go-version-file` and prefers `toolchain`; it also treats an explicit
`go-version` as beating `go-version-file` outright, and exports
`GOTOOLCHAIN=local` for the rest of the job.

Those three behaviours combine badly. The CLM lane originally passed
`build-metadata-action`'s `go_go_version` — documented as the `go`
directive alone — as `go-version`, which suppressed the file and so
the `toolchain` directive.

The consequence is a **silent downgrade**, not a failure. An earlier
revision of this section claimed the scan failed outright with
`go.mod requires go >= X (running go Y; GOTOOLCHAIN=local)`. That is
wrong, and wrong in the direction that matters. Checked against Go
1.24.3: a module declaring `go 1.23.0` and `toolchain go1.25.3`
runs `go mod tidy` to completion under `GOTOOLCHAIN=local`, exit 0,
silently ignoring the toolchain it asked for. The quoted error comes
from the **`go`** directive being unsatisfied, and this code path
could never produce it: `go_go_version` installs exactly that
directive's version, so it is satisfied by construction.

So the **CLM lane** built and scanned on the Go the project had
deliberately moved away from, and reported success. Nexus IQ
received a result; nothing indicated which toolchain produced it.
The Sonar lane was never affected — it reached `setup-go` through
`go-test-action`, which reads the file — so the defect was one lane
wide, and that is exactly why it was worth recording rather than
quietly repairing. That is the D12 hazard again rather than an
outage, which makes the case for reading the file stronger, not
weaker: a loud failure would at least have been noticed.

So Go version selection is the one place the lanes do **not** reach
for the shared metadata action. Issue #43 proposed the opposite —
extending `build-metadata-action` to the Sonar lane's Go path for
consistency with the JDK — and following it would have propagated
this defect rather than removed it. `build-metadata-action` does emit
`go_toolchain` beside `go_go_version`, so a correct value can be
composed from the two, but doing so restates parsing setup-go already
performs, including release-candidate toolchains and the
`GOTOOLCHAIN=local` escape.

The lanes therefore align on `go-version-file`, which both already
reach: the CLM lane passes it to `setup-go` directly, and the Sonar
lane through `go-test-action`, whose `go_version_file` defaults to
`go.mod` and yields only to an explicit `go_version`. The JDK
comparison does not carry over, because `actions/setup-java` has no
equivalent of reading the build file itself.

Checked 2026-08 against `setup-go` v6.5.0 and v7.0.0,
`build-metadata-action` v0.8.0, and Go 1.24.3 for the runtime
behaviour above. Both lanes now publish the Go version they
resolved, and `testing.yaml` compares each against the fixture's
`go.mod`: a mismatch, or a lane reporting no version, fails. No
fixture carries a `toolchain` directive yet, so until one does the
check warns and records the gap in the job summary rather than
asserting an equality that cannot distinguish anything (#75).

### D22 — The build names the coverage it measured

`maven-build-action` aggregates JaCoCo across a reactor and reports
the result as `coverage_report_paths`; the Sonar lane forwards it to
`sonar.coverage.jacoco.xmlReportPaths`.

Maven analysis mode could derive the paths from the project model and
did. CLI mode never reads that model, so coverage rested on
`sonar-project.properties` or a default glob, and a reactor whose
modules report anywhere else scanned with no coverage while still
publishing a figure. Naming the paths the build measured makes both
backends read the same reports, and makes a `cli`-mode Java scan
correct for any reactor shape rather than only the conventional one.

An empty value is a statement rather than an absence: the build
measured no aggregate, because the project places its own coverage
data, binds no JaCoCo agent, or the aggregation backed off. The lane
surfaces that in the log and the job summary instead of letting the
fallback publish a figure nobody chose. Both outcomes produce a
coverage number, and a wrong one reads exactly like a right one —
the D12 hazard in its coverage form.

### D23 — The Go CLM scan reads what the build resolved

Sonatype's Go Application Analysis page (last modified 18 February
2026) ranks its two supported inputs: `go.list` "provides the most
accurate results because it reflects the dependencies resolved by the
Go tooling during build", while `go.sum` is "supported, but may
include dependencies that are not used by the application". D20
shipped `go.sum` because the Jenkins job it replaced used it. This
lane now generates `go.list` by default, with `go_scan_target: 'sum'`
kept for projects mid-cutover that need their old numbers to hold
still.

The difference is not theoretical. Against this repository's own Go
fixture, `go.sum` names five modules and the build resolves four:
`gopkg.in/check.v1` sits in the checksum file without ever being
reached. Every finding against it would have been a finding about
nothing the project ships.

**`-test` is on, and that decision is the whole design.** Sonatype
treats the flag as optional and writes the result to a differently
named file. Taking that at face value here would have been a mistake:
the same fixture reaches all four of its external modules only from
`_test.go`, so the documented invocation produces a file with no
modules in it whatsoever. Since `go.sum` has always carried test-only
modules, defaulting to a target that drops them would have narrowed
what CLM evaluates estate-wide while presenting as an accuracy
improvement. Accuracy was the point; less coverage was not.

The generated file is filtered before it is checked. The template
emits an empty line per standard-library package, so an unfiltered
run of that fixture yields a one-byte file of pure newline — which
`[ -s ]` accepts, and which the CLI would scan as a project with no
dependencies. Stripping blank lines first is what gives the emptiness
check any meaning, and turns the D12 hazard into a failed job.

Two consequences a caller should expect. The first is that `go.sum`
still matters on this path even though nothing analyses it: `go list`
verifies checksums while resolving, so an incomplete file fails the
step rather than being rewritten — verified on the fixture, exit 1
with `missing go.sum entry` and the file left untouched. That is the
drift signal `go mod tidy` would otherwise have provided, which is
what makes skipping tidy here safe rather than merely convenient.

That behaviour is `-mod=readonly`, the default since Go 1.16, and the
lane does not pass the flag explicitly. Two configurations fall
outside what was tested. A module declaring a `go` directive below
1.16 gets a toolchain that could still write to `go.sum`. A module
with a `vendor/` directory selects `-mod=vendor` instead, where
resolution comes from `vendor/modules.txt` and checksums are not
consulted at all — inconsistency there fails differently rather than
not failing. Forcing `-mod=readonly` would make the guarantee
unconditional at the cost of breaking vendored projects, which is a
separate decision with its own consumers to find first.

What `go list` does **not** do is type-check. It loads and resolves
packages, so it fails on parse errors, unresolvable imports and the
missing checksums above, but function bodies are never compiled:
against the fixture, a deliberate type error makes `go build` exit 1
while `go list -compiled -deps -test` exits 0 and emits the full
module set. `-compiled` populates package metadata and does not imply
otherwise. Issue #41 assumed the opposite when weighing this change,
and so did an earlier draft of this entry. The correction is in the
change's favour: adopting `go.list` adds a narrower failure surface
than the issue feared, and `build_permit_fail` does not soften what
remains, deliberately, as with the other Go steps.

### D24 — `sonatype-lifecycle.yaml` gets a `python` `build_type`

Three O-RAN-SC Gerrit projects still run the legacy
`gerrit-tox-nexus-iq-clm` job: `pti-o2`, `smo-ves` and
`ric-plt-xapp-frame-py`. That job is misnamed: its builder runs no
tox, only `pip download -r requirements.txt` into a directory the
Nexus IQ CLI then scans. Surveyed September 2026.

Resolving first is the point, and one of those consumers shows why.
Sonatype's [Python Application Analysis][py-app-analysis] reads only a
file named `requirements.txt`, and only its `==` lines. `pti-o2` pins
two of its eighteen requirement lines exactly, so a manifest scan
would evaluate two components; resolved, the same project yields 56
artefacts. A green manifest scan there would have evaluated almost
nothing — D12 exactly.

[py-app-analysis]: https://help.sonatype.com/en/python-application-analysis.html

The source is taken in order, first match winning: `requirements.txt`
for parity with the legacy job; then `uv.lock`, exported through uv so
the scan sees locked versions rather than fresh resolutions of the
same ranges; then `pyproject.toml` or `setup.py`, resolved as
installing the project would. `ric-plt-xapp-frame-py` needs the last:
it has no `requirements.txt`, so the legacy script, which hardcodes
that name, could not have resolved it at all.

The legacy builder also advertised a `REQUIREMENTS_FILE` parameter
that the script never read. No equivalent is offered: an input that
does nothing is worse than no input.

Four findings from resolving the real projects rather than reasoning
about them:

- **The interpreter changes what resolves.** Neither `smo-ves` nor
  `ric-plt-xapp-frame-py` declares `requires-python`, so uv picks the
  newest. Both then fail: `gevent==22.10.2` and `hiredis==2.0.0` ship
  no wheel for Python 3.12 or later, and building them from source
  fails. Both resolve cleanly under 3.11 (40 and 18 artefacts). The
  lane does not guess an older default; `python_version` pins it, and
  the failure names that input and points at the package responsible.
  Markers make it matter even when resolution succeeds: `pti-o2`
  yields 54 to 57 artefacts across 3.9 to 3.13.
- **`--frozen` scanned a stale lock green.** With a runtime
  dependency declared in `pyproject.toml` and absent from `uv.lock`,
  `uv export --frozen` exported cleanly and the scan passed without
  it, because `--frozen` reads the lock without checking it. The lane
  uses `--locked`, which fails on a stale lock and names the fix.
- **What looked like build tooling was not.** `pip download` on
  `ric-plt-xapp-frame-py` fetched `build`, `setuptools`, `packaging`
  and `pyproject_hooks`, which read as build-backend leakage of the
  kind `go.sum` suffers from. They are genuine runtime dependencies,
  declared by `inotify`, `ricsdl`, `redis` and `build` respectively,
  so nothing is filtered.
- **The lane resolves for Linux.** Markers are evaluated on the
  runner, so a dependency confined to `sys_platform == 'win32'` is not
  scanned. The legacy job, on a Linux builder, behaved identically.

No `continue-on-error`, as for the Go steps: a failed resolution
leaves the scan target empty or partial, and `build_permit_fail`
softening that would scan a fraction of the graph as though it were
whole. An empty result also fails, since a project depending on
nothing outside the standard library scans identically to a
resolution that silently fetched nothing.

uv provisions the interpreter, so the lane needs no `setup-python`,
and supplies `uv export` for lock files; pip does the resolving,
because uv has no download command.

A Python project that keeps the default `build_type: 'none'` meets
the same hazard silently. Both of this organisation's own callers are
uv projects scanned that way: `http-api-tool-docker` pins 14 runtime
packages in `uv.lock` and reported no components, `lftools-uv` pins 79
and reported 4. So the scan job now warns, through an annotation and
the step summary, when `build_type` is `none`, `scan_targets` is left
at `.`, and `path_prefix` holds `pyproject.toml`, `setup.py`,
`setup.cfg`, `uv.lock` or `requirements.txt` but neither `poetry.lock`
nor `Pipfile.lock`, which Nexus IQ reads directly. It warns rather
than fails so that every existing caller keeps working; escalating it
is for a later release. For the same reason it enters `path_prefix`
itself and stays silent when that names no directory: `none` mode
never uses `path_prefix`, and a missing `working-directory` would
fail the step before its script ran. Two facts back the advice it gives, both
verified on 2026-11-01. Python mode yields exact matches on the live
server: with CLI 2.13.0-01, scanning `http-api-tool-docker`'s resolved
wheels found 14 components, all exact. And the CLI's default
`dirExcludes=**/.*` does not exclude the scan target itself, so the
dot-directory `.python-deps` is scanned rather than skipped.

### D25 — The Go SBOM stays on `cyclonedx-gomod`

D20 left open whether `lfreleng-actions/sbom-action`, which wraps
syft, could replace the lane's hand-installed `cyclonedx-gomod`, and
with it generalise `scan_mode: 'sbom'` to every ecosystem (issues #39
and #40). It cannot, for Go, and generalising is not needed.

Checked 2026-09-25 with the exact generators each path would run:
`cyclonedx-gomod` v1.10.0, the lane's pin, and syft v1.51.1, the
default of the `download-syft` step `sbom-action` v0.2.0 pins. Both ran
on `lfreleng-actions/test-go-project` and on `onap/policy-opa-pdp`,
the lane's one real `sbom`-mode caller. Every Go package URL each
emitted was then looked up in Nexus IQ through its read-only
component-details API, which creates no application and no report.

**Identification is identical.** Of the 80 modules both generators
report for `policy-opa-pdp`, all 80 are matched the same way, with
the same vulnerabilities and licences, and both find the same four
distinct vulnerabilities. `cyclonedx-gomod` appends `goos`, `goarch`
and `type` qualifiers to each package URL and syft does not; Nexus IQ
echoes each back without them, so they do not affect matching.

**Scope is not.** syft reads `go.sum`: it reports 23 more modules
for `policy-opa-pdp`, none of which is in the project's build or
test graph, and four of which Nexus IQ cannot identify. That is the
over-reporting D23 moved the CLI path away from. It also catalogues
the project's own GitHub Actions from `.github/workflows` as
components — 17 entries there — and describes the root module by a
package URL with no version, which the component-details API rejects
with HTTP 400.

**The dependency graph is thinner.** `cyclonedx-gomod` records 392
dependency edges for `policy-opa-pdp` under a root component naming
the application; syft records 240, across 56 dependency entries,
under a root that is the scanned directory. Direct and transitive
attribution in the Application Composition Report rests on that
graph. How Nexus IQ renders the thinner one was not checked, since
that needs an upload; it could only confirm the result, not reverse
it.

So syft would not be a like-for-like replacement for Go: it would
widen the scanned set past what the application uses, add CI actions
to a CLM application, and weaken attribution. `sbom-action` has no
`cyclonedx-gomod` backend — its `cyclonedx` backend drives the Maven
and Gradle plugins — so there is nothing to switch to without first
building one.

Generalising `sbom` to other ecosystems has no remaining driver. It
was proposed for "Python and Node.js projects wanting CLM coverage";
Python now has a CLI path (D24), and Node.js projects already run the
lane's CLI scan. The CLI path is also the better one: `sbom` is
fire-and-forget, with no synchronous policy verdict, and exists for
parity with projects migrating off Jenkins's REST branch. So `sbom`
stays Go-only, and the validation rejecting it for any other
`build_type` is a standing restriction rather than a placeholder.

One inconsistency is recorded rather than fixed. `cyclonedx-gomod mod`
excludes test dependencies unless passed `-test`, and the lane does
not pass it, so `sbom` mode leaves out the test-only modules D23 made
the CLI path include. On the fixture, whose dependencies are all
test-only, the SBOM names no dependency at all. Adding `-test` would
change `policy-opa-pdp`'s results — 81 components to 82 — and that
project pinned `sbom` precisely so its results would match the
Jenkins job it replaced. It belongs with any change that project
agrees to, not in a silent default change.

### Legacy defects not carried forward

The audit of the source SonarCloud workflows found the following. None
reproduce in the lane, and each is worth knowing when comparing a
migrated project's results against its history.

- **The token never reached the scanner in four of seven variants.**
  `autotools`, `cmake` and `generic` passed `SONAR_TOKEN` as step-level
  `env` on the `uses:` step. The action sets `SONAR_TOKEN` from its own
  `sonar_token` input at step level, which takes precedence, so the
  inherited value was overwritten with an empty string. `tox` passed
  `SONAR_TOKEN` as a `with:` key the action does not declare.
- **`SONAR_ARGS` and `SONAR_PROJECTBASEDIR` were declared but unused** in
  `autotools`, `cmake`, `generic` and `prescan`. Callers setting them saw
  no effect.
- **`no_checkout` was unset in four variants** that had already checked
  out and built. The action's own checkout then ran over the workspace,
  discarding the build output the scan depended on.
- **`composed-tox` never delivered coverage to the scanner.** The tox run
  and the scan were separate jobs with no artefact transfer, so the
  report existed on a runner the scanner never saw.
- **`composed-maven` passed the token on the Maven command line** as
  `-Dsonar.login=<token>`, visible in process listings and frequently in
  build logs. It also used the deprecated `sonar.login` property.
- **Template injection** in `autotools`, `cmake`, `prescan` and
  `generic`: `PRE_BUILD_SCRIPT` and `PRE_BUILD_SCRIPT_PATH` interpolated
  straight into `run:` blocks and into `$GITHUB_ENV`. The `go` variant
  had already been fixed and is the shape the lane follows.
- **`generic` splatted secrets into the environment** via a third-party
  action, and guarded its pre-build step with
  `hashFiles(inputs.PRE_BUILD_SCRIPT)` while executing the same input as
  a command.
- No `timeout-minutes` anywhere, Python 3.8 hardcoded, and a mix of
  `ubuntu-latest` and `ubuntu-24.04`.

The CodeQL source workflow contributed two of its own:

- **A dead pip cache.** It restored `~/.cache/pip` into the analysis
  job. CodeQL stopped installing Python dependencies in action version
  3.25.0, and `setup-python-dependencies` has been ignored ever since,
  so nothing in that job populated or read the cache. Restoring a cache
  into a job holding `security-events: write` is also a cache-poisoning
  surface, so it bought a risk for no benefit. Dropped; CodeQL manages
  its own caching through `trap-caching` and `dependency-caching`.
- **A 360-minute timeout**, GitHub's maximum, on a `build-mode: none`
  Python scan that completes in minutes. A hung extraction burned six
  hours of runner time before failing. The lane defaults to 60 and
  exposes the value.

### Dropped inputs: what callers actually set

Several source-workflow inputs have no equivalent on the lanes, and the
migration audit could not initially establish whether anyone depended
on them. Surveying the callers settles most of it. Two kinds of
evidence appear below: a GitHub-wide code search for the input name
under `.github/workflows/`, and a read of sixteen caller files drawn
from the forty-seven that name a `composed-*` workflow, spanning ONAP,
O-RAN-SC, OpenDaylight and Akraino. Both were taken in August 2026,
against each repository's default branch.

- **`PRE_BUILD_SCRIPT_PATH`** is set by no caller anywhere. The name
  occurs only in the seven source workflows that declare it. The
  inline `PRE_BUILD_SCRIPT` fares no better: its one occurrence in the
  estate, `opendaylight/mdsal`, targets the tox verify workflow rather
  than a scan workflow. The two jobs that do run a pre-scan script,
  both in O-RAN-SC, use `PRE_BUILD_SCRIPT_URL` pointing into
  `o-ran-sc/ci-management` — which the lane keeps as
  `prescan_script_url`. Restored as `prescan_script_path`, not
  because anything was stranded but because those two URLs name
  `refs/heads/master` of another repository: content that can change
  after review, which is the property pinning exists to remove. The
  inline form stays dropped and should: a script body arriving as an
  input is a template-injection vector, where one checked into the
  repository under review passes the same review as the change it
  accompanies. The lane runs it rather than forwarding it, so the
  script executed is the one the lane checked out, and containment
  inside `GITHUB_WORKSPACE` is resolved against the real tree — a
  symlink leaving the checkout fails the job.
- **`OP_SECRET_REFERENCE`** is likewise set by no caller. The name
  occurs only in `reuse-sonatype-lifecycle.yaml`, which declares it.
  Deliberately not restored. The argument for it is real — a
  `{project}` placeholder resolved from `.gitreview` lets one caller
  configuration serve a whole Gerrit host, where `maven_server_password`
  fans a secret out per repository — but nothing in the estate is
  waiting, and restoring it means adding a 1Password service-account
  credential to the lane's `secrets:` interface for every caller,
  whether or not they use it. The design to build when a
  multi-repository Gerrit onboarding calls for it: `credential-load-action`
  rather than inline reference parsing, mutually exclusive with
  `maven_server_password`, failing clearly when both arrive.
- **`MVN_POM_FILE`** is set by two callers, in four jobs, and every
  value names a file called `pom.xml`: `pom.xml` in `onap/ccsdk-sli`,
  and `pmproducer/pom.xml`, `influxlogger/pom.xml` and
  `datafilecollector/pom.xml` in `o-ran-sc/nonrtric-plt-ranpm`. The
  directory varies; the filename never does. `path_prefix` already
  selects the directory, so nothing in the estate needs the
  non-standard filename this input existed to permit. Restored
  anyway, as `mvn_pom_file` on both lanes: `maven-build-action`
  already accepted it, so the gap was plumbing rather than
  capability, and leaving a lane unable to express something the
  action beneath it can costs more to explain than to fix. The Sonar
  lane passes the same value to `sonar-maven-plugin` as `-f`, since
  naming a POM for the build alone would analyse a different module
  set than the one just built. It takes a **filename**, not a path:
  a directory component would move Maven's build root, and its
  report with it, out from under where the scan action looks for it,
  skipping the quality gate silently. Setting it also requires
  `java_version`, because `build-metadata-action` detects the build
  JDK by reading `pom.xml` and would otherwise fall back to 21.
- **`ENV_SECRETS`** is the literal `"{}"` everywhere it appears in the
  sample. No scan caller puts a secret into the build environment, so
  the third-party environment-splatting action has no requirement
  behind it.
- **`ENV_VARS`** carries two shapes. One job sets `MAVEN_OPTS`, which
  is `mvn_opts` on both lanes. The other nine set
  `SONARCLOUD_QUALITYGATE_WAIT` and `SCAN_DEV_BRANCH`, which name scan
  behaviour rather than build environment, yet reach the build through
  `maven-build-action`'s `env-vars` while the analysis itself runs as
  `sonar-maven-plugin`; whether they ever took effect is unclear. The
  lane covers the first intent with `wait_for_quality_gate` and
  `fail_on_quality_gate` as typed inputs.

  Neither is restored. `ENV_SECRETS` has no requirement behind it at
  all. `ENV_VARS` has one value already served by a typed input and
  one that appears inert, and nine jobs carrying an inert setting are
  evidence of copy-paste propagating, not of demand — a migration is
  the moment to stop propagating it. Should a project state a genuine
  per-project build variable requirement, the answer is a typed,
  explicitly declared input with secrets arriving through `secrets:`,
  not the opaque JSON blob and third-party environment-splatting
  action this replaced.

This records what callers set, not a refusal to serve the underlying
need — a project could want any of these tomorrow, and a fresh issue
stating the requirement is the place to argue for them. Two are now
served: `mvn_pom_file` and `prescan_script_path` both landed, the
first because the action beneath the lane already accepted it, the
second because the alternative in live use names a mutable branch.
The other three stay out on the evidence above. None of the omissions
blocks the migration, and a replacement should be designed against a
stated requirement rather than restored on the assumption that the old
input was load-bearing.

## Shared input vocabulary

Common to every lane, matching the sibling repositories:

`repository`, `ref`, `path_prefix`, `harden_runner_egress`,
`harden_runner_allowlist`, `harden_runner_supplemental_allowlist`,
`harden_runner_supplemental_unpinned`, `harden_runner_extra_endpoints`,
`gerrit_refspec`, `gerrit_project`, `gerrit_branch`, `gerrit_url`,
`repository_metadata` (all but the Scorecard lane), and
lane-appropriate `*_permit_fail` toggles. The five `harden_runner_*`
inputs match every other `*-workflows` repository in name, type and
default.

The source workflows used three different idioms for the allow-list
(`harden_runner_config`, hardcoded, and hardcoded plus
`extra_allowed_endpoints`) and three for failure tolerance (`warn_only`,
bare `continue-on-error`, and nothing). Both are normalised here.

## Conventions inherited from the template

- Workflow `name:` prefixed `[R]`.
- All `workflow_call` inputs `required: false`, lowercase snake_case.
- Top-level `permissions: {}`; minimal per-job grants; `timeout-minutes`
  on every job.
- `gerrit-validate` as the DAG root, always running so gating dependents
  does not trip GitHub's skipped-need propagation.
- Dual checkout switched on `gerrit_refspec`, with
  `persist-credentials: false` on every checkout.
- Harden-runner triple per network-touching job; block is the
  default-safe branch and audit an explicit opt-in.
- Never `secrets: inherit`; declare secrets explicitly.
- Never interpolate `${{ }}` into `run:` blocks; env-mediate.
- Each lane, as it lands, ships
  `examples/<lane>/{github.yaml,gerrit.yaml}`; `testing.yaml` calls lanes
  by self-repository `$/` path.

## Validation gate

Every lane must pass, with no exceptions:

- `zizmor --persona auditor` — zero findings.
- `pre-commit run --all-files` — including yamllint, actionlint and
  workflow schema validation.

## Follow-ups

1. Port the six lanes (Phases 2–4), CLM first.
2. Reinstate `testing.yaml`, wired to real fixtures by
   self-repository path.
3. Publish a migration map from the old `reuse-*` names.
4. Pilot the CLM lane on ONAP `usecase-ui`, then roll to the remaining
   repositories.
5. Deprecate `lfit/releng-reusable-workflows`.

Note on fixtures: pinned fixture repositories produce *decaying* audit
results, because advisory databases are queried live while the pin is
frozen. Audit legs against fixtures should be reported but not gated.
