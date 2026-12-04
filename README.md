<!--
SPDX-License-Identifier: Apache-2.0
SPDX-FileCopyrightText: 2026 The Linux Foundation
-->

# 🔐 Security Workflows

<!-- prettier-ignore-start -->
<!-- markdownlint-disable-next-line MD013 -->
[![Linux Foundation](https://img.shields.io/badge/Linux-Foundation-blue)](https://linuxfoundation.org/) [![Source Code](https://img.shields.io/badge/GitHub-100000?logo=github&logoColor=white&color=blue)](https://github.com/lfreleng-actions/security-workflows) [![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://opensource.org/licenses/Apache-2.0) [![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/lfreleng-actions/security-workflows/badge)](https://scorecard.dev/viewer/?uri=github.com/lfreleng-actions/security-workflows)
<!-- prettier-ignore-end -->

Reusable GitHub Actions workflows that scan and audit Linux Foundation
projects for security and supply-chain risk. Each workflow is a
standalone **lane**: a caller invokes it directly, alongside whatever
build pipeline the project already runs.

These lanes are ecosystem-agnostic. Nexus IQ CLM, for example, serves
Maven, Gradle and Node.js projects alike, which is why they live here
rather than in a language-specific repository such as
[`java-workflows`](https://github.com/lfreleng-actions/java-workflows).

## Status

**Under construction.** This repository starts from
`workflows-template`, drops its generic build/test/release skeletons,
and picks up the security lanes from
`lfit/releng-reusable-workflows`, which retires once they land.

<!-- markdownlint-disable MD013 -->

| Lane | Purpose | Status |
| ---- | ------- | ------ |
| `sonatype-lifecycle.yaml` | Nexus IQ CLM dependency scan, with optional pre-scan build | **Available** |
| `sonarqube-cloud.yaml` | SonarQube Cloud static analysis, with optional pre-scan build | **Available** |
| `zizmor.yaml` | GitHub Actions workflow audit, SARIF publishing | **Available** |
| `openssf-scorecard.yaml` | OpenSSF Scorecard supply-chain health | **Available** |
| `package-hardening-audit.yaml` | Package manager hardening audit | **Available** |
| `codeql.yaml` | CodeQL static analysis, matrix over languages | **Available** |
| `action-pin-audit.yaml` | GitHub Actions `uses:` pin and reference audit | **Available** |

<!-- markdownlint-enable MD013 -->

All seven lanes are now available, and they supersede
`lfit/releng-reusable-workflows`. A migration map ships with the first
release.

## Design

Read [`docs/BRIEF.md`](docs/BRIEF.md) for the design decisions: why the
lanes live in a dedicated repository, how they compose with build
pipelines, the input vocabulary they share, and the per-lane Gerrit
posture.

## Composition

Lanes are **standalone**. They never call one another, and they never
call a build workflow. Composition happens in the caller:

```text
.github/workflows/gerrit-clm.yaml     -> sonatype-lifecycle.yaml
.github/workflows/gerrit-verify.yaml  -> java-workflows/maven-build-test.yaml
```

This is deliberate. Reusable workflows that reference each other across
repositories must be SHA-pinned, so every release of one forces a bump
in the other; composing at the caller avoids that entirely. Where a lane
genuinely needs a build first (the CLM lane, which scans resolved
dependencies), it runs the build itself via a `build_type` input rather
than calling out to another workflow.

## Gerrit support

Lanes are Gerrit-aware: a caller that sets `gerrit_refspec` gets a
change checked out with `checkout-gerrit-change-action` in place of
`actions/checkout`. Vote and comment casting belong in the caller, never
inside the lanes themselves; each lane's `gerrit.yaml` example shows the
shape.

One exception, enforced upstream rather than by choice:
**`openssf-scorecard.yaml` cannot support Gerrit.** `ossf/scorecard-action`
restricts which steps may run in its job, and its publish API rejects
anything else with HTTP 400. A Gerrit checkout action cannot run there.
Scorecard also scores a GitHub repository as a whole, so a per-change
scan would tell you nothing useful in any case.

## Java test coverage

`sonarqube-cloud.yaml` runs `build_type: maven` builds through
[`maven-build-action`][mba], which aggregates JaCoCo coverage across a
reactor's subprojects. Callers need no extra input and no `pom.xml` glue.

Sonar reads coverage per subproject, so by default a subproject's report
counts the tests living in that same subproject and no others. Where tests
in one subproject exercise another's code — normal in a layered reactor —
Sonar drops that coverage without saying so. [Sonar's guidance][sonar-multi]
fixes this with a dedicated aggregator subproject, which in turn has to list
every subproject by hand; forget to add a new one and its coverage
disappears with no error. The action instead points every agent at one
execution-data file and reruns the report goal once the reactor has
finished, so nothing enumerates subprojects. Its README covers the cases
where it leaves a project's own arrangements alone.

One of those cases needs the caller's help. A parent POM that sets the
`jacoco.destFile` or `jacoco.dataFile` property reads as the project
placing its own execution data, and the action leaves the layout alone.
Where the project sets those properties but aggregates nothing itself,
coverage stays per subproject and Sonar reports a figure that looks
plausible rather than zero. Pass `jacoco_mode: 'shared'` to say the
reactor may write one file. OpenDaylight projects need this: `odlparent`
sets both properties.

**Migrating from Jenkins:** drop any JaCoCo flags the job passed in.
Carried over, they read as the project arranging coverage itself, and the
aggregation steps aside. Projects that merged execution data through a
property of their own (OpenDaylight's `odl.jacoco.aggregateFile`, and the
`pom.xml` profile behind it) need neither any more.

[mba]: https://github.com/lfreleng-actions/maven-build-action
[sonar-multi]: https://docs.sonarsource.com/sonarqube-cloud/analyzing-source-code/test-coverage/java-test-coverage#add-coverage-in-a-multi-module-maven-project

## Python (tox) builds

`sonarqube-cloud.yaml` runs `build_type: tox` builds through
[`tox-run-action`][tra], which runs tox itself on Python 3.11 or newer.
`python_version` and `python_version_file` name the Python for the tox
environments. With both left empty, a `.python-version` file at the
workspace root names it, as `actions/setup-python` reads one by default;
without that file, the runner's Python serves both.

Older Python versions still work. When the requested Python, from
either input or the root `.python-version`, resolves to a version below
3.11, the lane runs tox on Python 3.13 and sets
`TOX_OVERRIDE=testenv.default_base_python=python<major>.<minor>`, so
environments without a Python factor keep the requested Python. Factor
environments such as `py310`, and any `base_python` set in `tox.ini`,
choose their own. The job then warns, in the log and the step summary,
that the requested Python has reached end of life.

The lane rejects two inputs before the scan starts:

- `tox_envs` must be environment names separated by commas, with no
  spaces or options, for example `py312,lint`.
- `tox_parallel` must be `auto`, `all`, `off`, a number, or empty.

`path_prefix` must also resolve inside the workspace, symbolic links
included. tox still runs from `path_prefix`, which is also Sonar's
`projectBaseDir`, so a coverage report a tox environment writes relative
to the project lands where the analysis looks for it.

[tra]: https://github.com/lfreleng-actions/tox-run-action

## Nexus IQ scan results

`sonatype-lifecycle.yaml` takes `scan_summary` to choose how much the
scan writes to the job summary, and reports the scan's result as
workflow outputs, so a caller's vote or comment step can link to it.

<!-- markdownlint-disable MD013 -->

| Input | Type | Default | Effect |
| ----- | ---- | ------- | ------ |
| `scan_summary` | string | `'outcome'` | `'outcome'` summarises the scan's outcome, `'full'` reports the most the scan action can, `'none'` writes nothing |

| Output | Carries |
| ------ | ------- |
| `scan_id` | The Nexus IQ scan ID |
| `report_url` | The URL of the Nexus IQ report for the scan |
| `result_category` | The category of the scan's result (the scan action's `cli_exit_category`) |

<!-- markdownlint-enable MD013 -->

`'full'` costs more than space: the scan action uploads the scan's
result file as a run artifact inside the scan step, and a failed upload
fails the scan. The lane rejects any other value before the scan
starts. The job summary, and that artifact, are as visible as the run:
anyone who can read the run can read them.

The three outputs carry values from the Nexus IQ server. Treat them as
data: pass them to a step through `env:`, and never expand them with
`${{ }}` inside a `run:` block.

`scan_mode: 'sbom'` skips the scan action, so `scan_summary` has no
effect there and all three outputs are empty: Nexus IQ evaluates the
uploaded SBOM after the job ends. That path writes its own job-summary
section instead, saying the SBOM went to the application and that the
result is on the Nexus IQ server.

## Usage

Each lane ships two callers under `examples/<lane>/`, added alongside
the lane itself. Copy one into your project's `.github/workflows/`
directory and replace the placeholder `uses:` SHA with a pinned release:

- `github.yaml` — a plain GitHub-native caller.
- `gerrit.yaml` — a Gerrit-wrapped caller for projects where Gerrit is
  the source of truth, integrating with `gerrit_to_platform`
  voting/commenting.

Inputs are optional and default to the canonical behaviour; read the
`inputs:` block at the top of each workflow for the documented list.
[Egress allow-list](#egress-allow-list) describes the five
`harden_runner_*` inputs that every lane shares.

## Egress allow-list

Every network-touching job runs harden-runner in block mode, allowing
the endpoints on the organisation allow-list and nothing else. Each lane
takes the same five inputs to shape that list:

<!-- markdownlint-disable MD013 -->

| Input | Type | Default | Effect |
| ----- | ---- | ------- | ------ |
| `harden_runner_egress` | string | `'block'` | `'audit'` logs egress without blocking it; any other value blocks |
| `harden_runner_allowlist` | string | the organisation list, pinned | The baseline allow-list |
| `harden_runner_supplemental_allowlist` | string | `''` | A second list merged with the baseline, in the same coordinate grammar |
| `harden_runner_supplemental_unpinned` | boolean | `false` | Lets the supplemental list omit `@ref` and follow its default branch |
| `harden_runner_extra_endpoints` | string | `''` | Inline `host[:port]` tokens, separated by spaces or newlines |

<!-- markdownlint-enable MD013 -->

The lanes pass all five to
[`harden-runner-block-action`](https://github.com/lfreleng-actions/harden-runner-block-action),
whose README defines the coordinate grammar and the search chain. The
`openssf-scorecard.yaml` scan job is the one exception: Scorecard
restricts the steps its job may run, so that job keeps a fixed list and
the inputs apply to its summary job. The same restriction stops the scan
job waiting for harden-runner's agent to finish starting, so it retries
a failed analysis once; [the design brief](docs/BRIEF.md) gives the
reasoning and the limits of that retry.

An organisation that needs hosts beyond the shared list keeps its own
supplemental list and names it. A caller in that organisation may
follow the list on its default branch, so an update reaches every
project without a pin bump. ONAP, for example, adds
`registry.nordix.org` this way:

```yaml
    with:
      harden_runner_supplemental_allowlist: 'onap//'
      harden_runner_supplemental_unpinned: true
```

The action allows an unpinned list from the calling organisation alone.
A list from another organisation must carry an `@ref`, pinned to a
commit SHA, like the baseline:

```yaml
    with:
      harden_runner_supplemental_allowlist: 'other-org//<path>@<commit-sha>'
```

Naming a supplemental list makes it required: the lanes set the
action's `supplemental_required` whenever the input is non-empty, so a
list that does not resolve fails the job when it loads, rather than at
the first blocked connection.

`harden_runner_extra_endpoints` is the short-term fix, for a host a job
needs today:

```yaml
    with:
      harden_runner_extra_endpoints: 'downloads.example.org:443'
```

The lasting fix is a change to the organisation's supplemental list, or
to the shared list, after which the caller drops the inline endpoint.

An unpinned list changes under a caller without a commit. The action's
`supplemental_source` and `supplemental_sha` outputs record the
coordinate it resolved and the commit it read, giving each run an audit
trail.

## Repository metadata

Every lane except `openssf-scorecard.yaml` starts with a
`Repository Metadata` job, as the build and release workflows in the
language repositories do. It runs
[`repository-metadata-action`](https://github.com/lfreleng-actions/repository-metadata-action)
and writes a summary of the execution environment, such as the
repository, event and ref, to the run summary. Under a Gerrit wrapper,
where the caller sets `gerrit_refspec`, it also reports the Gerrit
change.

The job is informational:

- It sets `continue-on-error`, so a failure there never fails the run,
  and no other job needs it or reads its outputs.
- It holds `contents: read` alone, which every caller already grants;
  callers need no change.
- It runs after the input-validation job, so it never checks out
  unvalidated Gerrit inputs, and it hardens and checks out as the
  lane's main job does.

One input controls it:

<!-- markdownlint-disable MD013 -->

| Input | Type | Default | Effect |
| ----- | ---- | ------- | ------ |
| `repository_metadata` | boolean | `true` | `false` skips the job; set it when another workflow in the same run already writes the section |

<!-- markdownlint-enable MD013 -->

The Scorecard lane has no such job. It would have to harden as that
lane's scan job does, and the scan job's curated allow-list, fixed by
the Scorecard API's step restrictions, does not admit the hosts the
metadata action reaches.

## Conventions

Shared with `python-`, `go-`, `node-` and `java-workflows`:

- Workflow `name:` prefixed `[R]`; no `reuse-` filename prefix.
- Top-level `permissions: {}`, explicit least-privilege per job, and
  `timeout-minutes` on every job.
- A `gerrit-validate` job as the DAG root, failing fast when a caller
  supplies `gerrit_refspec` without the project, branch and URL the
  Gerrit checkout also needs.
- Harden-runner on every network-touching job: block mode by default,
  with `harden_runner_egress: 'audit'` as an explicit opt-out. Anything
  other than `audit` means block, so a typo cannot weaken the posture.
- Every `uses:` pinned to a full **commit** SHA (never an annotated tag
  object) with a `# vX.Y.Z` comment.
- `persist-credentials: false` on every checkout.
- Never interpolate `${{ }}` into `run:` blocks; env-mediate instead.
- `zizmor --persona auditor` must report zero findings.
