# build-pypi-package-action

[![CI](https://github.com/durandtibo/build-pypi-package-action/actions/workflows/ci.yaml/badge.svg)](https://github.com/durandtibo/build-pypi-package-action/actions/workflows/ci.yaml)
[![Nightly](https://github.com/durandtibo/build-pypi-package-action/actions/workflows/nightly.yaml/badge.svg)](https://github.com/durandtibo/build-pypi-package-action/actions/workflows/nightly.yaml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/durandtibo/build-pypi-package-action/badge)](https://scorecard.dev/viewer/?uri=github.com/durandtibo/build-pypi-package-action)
[![License](https://img.shields.io/badge/license-BSD--3--Clause-blue)](LICENSE)
[![Latest release](https://img.shields.io/github/v/tag/durandtibo/build-pypi-package-action?label=release)](https://github.com/durandtibo/build-pypi-package-action/tags)

A composite GitHub Action that builds a Python package (sdist + wheel), validates it, and blocks the
workflow before a bad release can go out.

Point it at a repo with a `pyproject.toml`, and it builds the distributions with
`uv`, checks their metadata, verifies the version being built is actually safe to publish, smoke-tests
the wheel in a clean environment, and uploads everything as a workflow artifact — ready for a
publish step
right after it.

## Why use it

Releasing a Python package to PyPI is unforgiving — you can't overwrite or delete a bad version
once it's
up. This action exists to catch the usual ways that goes wrong _before_ the publish step runs:

- A `workflow_dispatch` dry run accidentally targets a real release version instead of a pre-release.
- A tag doesn't actually match the version in `pyproject.toml`.
- The version being built is already on PyPI (a duplicate/stale release).
- The wheel (and so the sdist it is built from) doesn't actually install or import.

If any of these are true, the action fails the job and nothing gets published.

## How it works

The action is a sequence of small steps, grouped by topic and numbered `N.x` in the log. Each step
has one purpose and one `failed-check` id (see [Outputs](#outputs)).

### 0.x Setup

- `0.1` installs `uv` (version from `uv-version`) and the requested Python version
  ([`astral-sh/setup-uv`](https://github.com/astral-sh/setup-uv), without cache: a release build never
  consumes or writes one).
- `0.2` defines the `fail` helper used by every later step. It records the id of the failed check
  and escapes the annotation text.

### 1.x Build and package checks

- `1.1` builds the sdist and wheel into `dist/` with `uv build --clear --no-sources`, so stale files
  and `[tool.uv.sources]` overrides cannot change what is released (`build`).
- `1.2` fails unless `dist/` holds exactly one wheel and one sdist (`dist-contents`).
- `1.3` opens the wheel and the sdist once and extracts facts only, no verdict: name, version, missing
  metadata fields, unwanted files, import name. The name and version come from the built wheel's
  metadata, not from a second parser of `pyproject.toml`, so static and dynamic versions behave the
  same and the guards check what is uploaded. It also lists the top-level packages and modules of
  the wheel.
- `1.4` fails if the wheel has no `Summary` or no `Requires-Python` (`metadata-fields`).
- `1.5` resolves the module to import, never by guessing (`import`): the `import-name` input if set;
  else the top-level names of the wheel (names starting with `_` are dropped if a public one
  remains), where the one named like the distribution wins, else the only one. If several remain, it
  fails and lists them.
- `1.6` fails if either file contains `.env` (not `.env.example`), `.git`, `.pypirc`, SSH keys, `.pem`
  files, `__pycache__`, `.pyc` or `.DS_Store` (`unwanted-files`).
- `1.7` fails if a file exceeds PyPI's default 100 MiB limit (`size`).
- `1.8` only warns about a platform-specific wheel, which one runner cannot cover for every platform.
- `1.9` validates the metadata with `twine check --strict` (`twine`). It runs last, after the cheap
  local checks, because it needs a download. `twine` is pinned (`twine-version`), and so are its dependencies
  (`uvx --exclude-newer`) when `twine-exclude-newer` is set; it is disabled by default.

### 2.x Release guards

- `2.1` fails on a local version such as `1.2.3+abc` (setuptools-scm on an untagged commit), which PyPI
  rejects (`local-version`).
- `2.2` **manual runs:** on `workflow_dispatch`, fails unless the version is a pre-release (contains
  `aN`, `bN`, `rcN` or `.devN`, e.g. `1.2.3a1`, `1.2.3.dev1`). Final and post releases (`1.2.3`,
  `1.2.3.post1`) must go through a tag push (`manual-version`).
- `2.3` **tag pushes:** on any tag push (`refs/tags/*`), fails unless the tag is exactly `v` + the
  normalized package version (`v1.2.3` for `1.2.3`; `v1.0.0-rc1` is rejected, the tag is `v1.0.0rc1`)
  (`tag`).
- `2.4` **duplicate releases:** queries `https://pypi.org/pypi/<name>/<version>/json` (name normalized
  per PEP 503, 20 s timeout, 3 retries). Only an HTTP 404 passes: a 200 fails because the version is
  published, and any other answer (network error, 429, 5xx) fails too because the check could not prove
  the version is free. It does not detect versions on other indexes (e.g. TestPyPI) (`published`).

### 3.x Smoke tests

- `3.1` installs the wheel into a throwaway environment and imports that module in isolated mode
  (`smoke-wheel`). There is no separate sdist test: `uv build` builds the wheel _from_ the sdist,
  so a
  wheel that imports proves the sdist is complete and builds. The sdist is still checked for unwanted
  files (`1.6`) and size (`1.7`).
- `3.2` loads every declared entry point (console scripts, plugins) from the installed wheel, so a typo
  in `[project.scripts]` fails here and not when a user runs the command (`entry-points`). An entry
  point that needs an optional dependency which is not installed fails this check too.

### 4.x Report and upload

- `1.10` computes the `hashes` output from `dist/`.
- `4.4` runs only after a failure and publishes the `failed-check` output.
- `4.1` writes the job summary; `4.2` adds `SHA256SUMS` when `checksum-file` is `true`; `4.3`
  uploads `dist/` (the wheel and the sdist, plus `SHA256SUMS` if requested) as a workflow artifact,
  kept for 5 days. The upload fails if `dist/` is empty. By default the publish job can upload the
  downloaded directory as is.

Every step is fail-closed: the first failing check stops the job, and nothing is uploaded after it.
A
failure is reported as an annotation and in the job summary, in the form _what failed, why, how to
fix_, with the values involved. The steps use `bash` and work on Linux, macOS, and Windows (Git Bash)
runners.

## Requirements

The calling repo must provide, at its root:

| Requirement      | Notes                                                    |
| ---------------- | -------------------------------------------------------- |
| `pyproject.toml` | Must resolve a `name` and `version` (static or dynamic). |

- The calling job must check out the repo (`actions/checkout`) before this action runs.
- The package must be buildable with `uv build` (any PEP 517 build backend). The smoke test imports
  the module resolved from the wheel (step `1.5`); it does not have to match the distribution name
  (`pyyaml` → `yaml`). If the wheel has several top-level modules and none is named like the
  distribution, the action fails: set `import-name`.
- The action builds in the repo root and writes to `dist/`. Existing contents of `dist/` are removed
  first.
- `dist/` must end up with exactly one wheel and one sdist (`.tar.gz`).

## Inputs

| Name                  | Description                                                                                                         | Required | Default                 |
| --------------------- | ------------------------------------------------------------------------------------------------------------------- | -------- | ----------------------- |
| `python-version`      | Python version used to build and smoke-test the package.                                                            | No       | `3.14`                  |
| `artifact-name`       | Name of the uploaded distribution artifact.                                                                         | No       | `dist`                  |
| `checksum-file`       | `true` to upload a `SHA256SUMS` file with the wheel and the sdist (see below).                                      | No       | `false`                 |
| `import-name`         | Module imported by the smoke test (e.g. `yaml` for `pyyaml`).                                                       | No       | resolved from the wheel |
| `uv-version`          | Version of `uv` to install.                                                                                         | No       | `0.13.7`                |
| `twine-version`       | Version of `twine` used by `twine check`.                                                                           | No       | `7.0.0`                 |
| `twine-exclude-newer` | Date (`YYYY-MM-DD`) after which packages are ignored when resolving `twine` and its dependencies; empty to disable. | No       | `""` (disabled)         |

`uv-version` and `twine-version` default to the versions this release was tested with, so builds are
reproducible. Override them to use other versions. `twine-exclude-newer` is empty by default, so
`twine`'s dependencies are not pinned by date; set a date to pin them. A `twine-version` published
after that date cannot be resolved: move the date forward or clear it.

With `checksum-file: true`, `dist/` and the artifact also hold `SHA256SUMS` (the lines of the `hashes`
output). A publish job verifies the downloaded files, then removes the file, because
`pypa/gh-action-pypi-publish` uploads every file of `dist/`:

```bash
cd dist && sha256sum --check SHA256SUMS && rm SHA256SUMS
```

The `python-version` is used for the build and for the smoke test; the package is not tested against
other versions, so run your own test matrix separately.

## Outputs

| Name              | Description                                                                               |
| ----------------- | ----------------------------------------------------------------------------------------- |
| `package-name`    | `Name` field of the built wheel's metadata (exact spelling of the build backend).         |
| `package-version` | Normalized version of the built wheel.                                                    |
| `hashes`          | Base64 of the `sha256sum` lines of the sdist and the wheel (SLSA `base64-subjects`).      |
| `failed-check`    | Diagnostic: id of the failed check, `unexpected` for any other failure; empty on success. |

`package-name` and `package-version` are read from the built wheel, so they are what gets uploaded,
and are available once step `1.3` has run. If an earlier step fails, the action fails and they are
empty.

`failed-check` is one of `build`, `dist-contents`, `twine`, `metadata-fields`,
`unwanted-files`, `size`, `local-version`, `manual-version`, `tag`, `published`, `import`,
`smoke-wheel`, `entry-points`. It is `unexpected` when a step outside the checks failed (installing
`uv`, an invalid `python-version`, the upload). It is meant for diagnostics and tests: the annotation
and the job summary already say what failed and how to fix it. To read it after a failure, set
`continue-on-error: true` on the action step.

## Usage

### Basic

```yaml
- uses: actions/checkout@v7

- name: Build package
  uses: durandtibo/build-pypi-package-action@v0.1.4
  with:
    python-version: "3.14"
```

### Reading the outputs

```yaml
- name: Build package
  id: build
  uses: durandtibo/build-pypi-package-action@v0.1.4

- name: Show package metadata
  env:
    PACKAGE_NAME: ${{ steps.build.outputs.package-name }}
    PACKAGE_VERSION: ${{ steps.build.outputs.package-version }}
  run: echo "${PACKAGE_NAME} ${PACKAGE_VERSION}"
```

### SLSA provenance

`hashes` is the input `base64-subjects` of the SLSA generic generator:

```yaml
jobs:
  build:
    outputs:
      hashes: ${{ steps.build.outputs.hashes }}
    steps:
      - id: build
        uses: durandtibo/build-pypi-package-action@v0.1.4

  provenance:
    needs: build
    permissions:
      actions: read
      id-token: write
      contents: write
    uses: slsa-framework/slsa-github-generator/.github/workflows/generator_generic_slsa3.yml@v2.1.0
    with:
      base64-subjects: ${{ needs.build.outputs.hashes }}
      upload-assets: true
```

### Custom artifact name

```yaml
- name: Build package
  uses: durandtibo/build-pypi-package-action@v0.1.4
  with:
    artifact-name: my-package-dist
```

### End-to-end release workflow

Use two jobs. The `build` job only needs `contents: read`; the `publish` job downloads the artifact
and
is the only one with `id-token: write` and the `pypi` environment, so the code that runs during the
build never sees the OIDC token. The workflow runs on manual dispatch (dry run with a pre-release
version) and on tag pushes (real release); only a tag push publishes. Publishing uses
[PyPI trusted publishing](https://docs.pypi.org/trusted-publishers/) (configure the trusted publisher
and the `pypi` environment first). The artifact holds the wheel and the sdist only, so the publish step
uploads the directory as is.

```yaml
name: Release

on:
  workflow_dispatch:
  push:
    tags:
      - "v*"

permissions: {}

jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
      - uses: durandtibo/build-pypi-package-action@v0.1.4 # or pin the commit SHA

  publish:
    needs: build
    if: startsWith(github.ref, 'refs/tags/')
    runs-on: ubuntu-latest
    environment: pypi
    permissions:
      id-token: write # trusted publishing
    steps:
      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
        with:
          name: dist
          path: dist/
      - uses: pypa/gh-action-pypi-publish@7245906fb61fa33a13554f9d5fb856fe61758086 # release/v1
```

## Versioning

Releases are tagged `vX.Y.Z` and are immutable. This repository does **not** publish floating tags:
there is no `v0` major tag and no `latest` tag, so `@v0` does not resolve. Always reference a full
release tag (`@v0.1.4`), or pin the full commit SHA of a release (as for any third-party action)
for a
reproducible build. Let your update bot bump it.

A workflow attaches a source archive and its Sigstore bundle (`.sigstore.json`) to each new
release. Check a downloaded archive with
`gh attestation verify <archive> --repo durandtibo/build-pypi-package-action`.

## Upgrading from v0.0.x

Breaking changes:

- **`SHA256SUMS` is off by default.** The artifact holds exactly the wheel and the sdist. Set
  `checksum-file: true` to upload it again (remove it before publishing).
- **`package-name` is read from the built wheel** (the exact `Name` field), not from `pyproject.toml`.
- **The module name no longer has to match the distribution name.** It is resolved from the wheel, or
  set with the new `import-name` input. The resolution fails closed: a wheel with several unrelated
  top-level modules needs `import-name` (before, the first one was picked silently, which could
  smoke test the wrong module).
- **Stricter checks that can fail a build that passed before:** a missing `Summary` or
  `Requires-Python`, `.env`/key/`__pycache__` files in the package, a local version (`1.2.3+abc`), an
  entry point that cannot be loaded, a post release on a manual run, and any PyPI answer other than
  404 in the duplicate check (a PyPI outage now fails the job).
- **The tag must be exactly `v` + the normalized version** (`v1.0.0rc1`, not `v1.0.0-rc1`).
- **`smoke-sdist` and `artifact-mismatch` are removed.** `uv build` builds the wheel from the
  sdist, so
  neither could fail independently of the wheel checks.
- New inputs `uv-version`, `twine-version` and `twine-exclude-newer` (defaults are the tested pins).
- New output `failed-check` (an id, or `unexpected`); `twine` is pinned and the `uv` cache is disabled.

## Development

The action is defined entirely in [`action.yaml`](action.yaml); there is no separate script. Use the
`Makefile` (`make help` lists the targets):

```shell
make format   # format YAML, Makefile, shell and Markdown files
make lint     # lint the same files
```

The `.make/` directory is shared with other repos and synced automatically by
`bot-sync-shared-makefile.yaml`; do not edit it here.

### Tests

The action can only be exercised end to end on GitHub Actions; there is no local test run.

- `test/fixtures/` holds throwaway packages (success path, edge cases such as dotted names, dynamic
  versions and an import name that differs from the distribution name, and failure paths such as a
  failing build, invalid metadata, an unimportable package, an already-published version, a missing
  `Requires-Python`, a packaged `.env`, a local version, a broken entry point, and a plain or post
  version on a manual run). They are not part of the action.
- `scripts/test-helper.sh` holds the assertions shared by the test workflows.
- `ci-action.yaml` is one reusable workflow that tests the action against the fixtures. Its boolean
  input `use-released` selects what it runs: `false` (called by `ci.yaml`) runs the action from the
  current checkout (`uses: ./`) with every row of `test/cases.json`; `true` (called by `nightly.yaml`)
  runs the last stable release with the rows marked `"released": true`, the features that release
  has. Both runs share the same jobs and assertions, so they cannot drift.
- The tests are split in two groups. **General behaviour** runs on the full matrix from
  `durandtibo/workflow-config-action` (every OS, Linux, macOS and Windows, and every standard Python
  version): the `test` job builds the fixture package, checks the outputs and checks that the uploaded
  artifact holds only the wheel and the sdist. **Edge cases** run on one runner: the case tables of
  `test/cases.json`, `accept` (packages that must build) and `reject` (packages that must fail, with
  the `failed-check` id that the failure must carry). A new case is a new row in that one file;
  `scripts/load-cases.sh` turns it into the job matrices.
- `reject-manual` only runs on `workflow_dispatch` and `reject-tag-mismatch` only when the workflow
  is run by hand on a tag ref (`gh workflow run ci.yaml --ref <tag>`), because a pull request job
  cannot reproduce those triggers. All other jobs are skipped on a tag ref.
- `test-export` runs the action from the exported archive (`git archive`) instead of the checkout.
- `.gitattributes` marks only `.make/`, `dev/`, `review/` and `test/` as `export-ignore`, so a
  release ships everything else. `make check-export` (`ci-export.yaml`) checks that the archive has
  the required files, not these directories, and stays small, because `uses: ./` runs the whole
  checkout and would hide a missing file.
- `make check-readme` (`ci-readme.yaml`) checks that the inputs, the outputs and the defaults in
  this README are the ones declared in `action.yaml`.

### Workflows

Files in `.github/workflows/` are prefixed by role:

| Prefix / file              | Role                                                                               |
| -------------------------- | ---------------------------------------------------------------------------------- |
| `ci.yaml`                  | Entry point (PRs, pushes to `main`, nightly, manual); calls the reusable workflows |
| `ci-format.yaml`           | Checks formatting and lints shell and YAML files                                   |
| `ci-action.yaml`           | Tests the unreleased action, or the last release, against the fixtures             |
| `ci-export.yaml`           | Checks the content and the size of the release archive                             |
| `ci-readme.yaml`           | Checks that the README documents the inputs and outputs of `action.yaml`           |
| `ci-verify-workflows.yaml` | Lints the workflow files; separate triggers so it can be a required check          |
| `lib-get-test-matrix.yaml` | Loads the OS and Python version matrices once                                      |
| `nightly.yaml`             | Nightly tests of the last stable release (`ci-action.yaml` with `use-released`)    |
| `release-sign-assets.yaml` | Attaches a signed source archive to each published release                         |
| `security-*.yaml`          | Dependency review and OSSF Scorecard                                               |
| `bot-*.yaml`               | Scheduled automation (pin actions, sync `.make/`, format files, cancel stale runs) |

## License

Distributed under the [BSD 3-Clause License](LICENSE).
