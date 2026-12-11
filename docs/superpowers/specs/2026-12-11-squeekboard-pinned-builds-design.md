# Squeekboard pinned builds, cache, fallback, and update PRs

**Date:** 2026-12-11

## Intent

Stop rebuilding the same pinned Squeekboard release every day while keeping the
OS image build working if an occasional package build fails. Upstream releases
must still be discovered, but they enter `main` only through a reviewed pull
request.

## Goals

- Keep the Squeekboard source version and SHA512 explicitly pinned.
- Reuse a successfully built RPM when the build inputs are unchanged.
- Compile automatically when version, checksum, build script, or build
  environment changes.
- Use `files/packages/squeekboard-custom.rpm` as a last-known-good fallback
  outside pull requests.
- Let pull requests expose compilation failures instead of falling back.
- Create or update an automated pull request when a newer stable upstream tag
  exists.
- Never save a fallback RPM as a fresh build cache entry.

## Non-goals

- Automatically merging update pull requests.
- Automatically building the newest upstream release without a pinned version
  and SHA512.
- Replacing the local fallback with COPR or another package repository.
- Fully pinning Fedora's spec file, merge-request patch, or build dependencies.

## Architecture

### Pinned release metadata

`.github/scripts/squeekboard-release.env` contains:

```bash
SQUEEKBOARD_VERSION="1.43.1"
SQUEEKBOARD_SHA512="..."
```

`build-squeekboard-rpm.sh` reads this file. The source archive and checksum stay
fixed until an update pull request changes both values.

### Image build

`build.yml` uses an exact-match GitHub Actions cache for
`/tmp/rpms/squeekboard-custom.rpm`. The key includes runner OS/architecture and
`hashFiles()` over:

- `.github/scripts/build-squeekboard-rpm.sh`
- `.github/scripts/squeekboard-release.env`
- `.github/workflows/build.yml`

Behavior by event:

| Event | Cache | Compile | Compile failure |
|---|---|---|---|
| Schedule | Exact restore | Only on cache miss | Local fallback |
| Push | Exact restore | Only on cache miss | Local fallback |
| Manual dispatch | Exact restore | Only on cache miss | Local fallback |
| Pull request | No restore/save | Always | Job fails |

The cached RPM is validated with `rpm --query --package` before use. An invalid
cache fails with an actionable error rather than being silently used.

A cache save happens only after a successful compile outside a pull request.
The fallback step copies and validates `files/packages/squeekboard-custom.rpm`
into `/tmp/rpms/squeekboard-custom.rpm`, emits a GitHub warning, and records the
RPM metadata in the job summary.

The final RPM source is recorded as `cached`, `compiled`, or `fallback`.

### Upstream update pull requests

`update-squeekboard.yml` runs daily and on manual dispatch:

1. `git ls-remote` lists upstream tags.
2. Only stable `vMAJOR.MINOR.PATCH` tags are considered.
3. The highest version is compared with `SQUEEKBOARD_VERSION`.
4. If it is not newer, the workflow exits without changes.
5. If it is newer, the updater downloads the archive, verifies that it is a
   readable tar archive, computes SHA512, and updates the metadata file.
6. A fixed automation branch is force-pushed and one open pull request is
   created or updated.

The regular build workflow ignores pushes to the automation branch so the pull
request event provides the single validation build. The update pull request is
merged manually. After merge, a normal push to `main` compiles and saves a new
cache entry.

The updater always checks out `main`, even for manual dispatches. Immediately
before creating the branch, it fetches `origin/main` again and compares its
pinned version with the selected upstream version. It proceeds only when the
upstream version is newer; otherwise it closes any stale automation PR instead
of risking a downgrade. The automation branch is based on `origin/main`.

The workflow uses the optional secret `SQUEEKBOARD_UPDATE_TOKEN` when present,
falling back to `GITHUB_TOKEN`. A fine-grained PAT in that secret allows PR CI
to start automatically. With only `GITHUB_TOKEN`, GitHub creates automated
`pull_request` runs in an approval-required state, so a maintainer must approve
the workflow run before the PR can be validated.

## Security and failure boundaries

- Update workflow permissions are limited to `contents: write` and
  `pull-requests: write`.
- Strict tag validation prevents untrusted tag text from reaching generated
  URLs, branches, or shell code.
- Pull requests do not write to the shared RPM cache.
- An updater failure does not affect the daily image build.
- A checksum computed from an archive pins what was downloaded; it is not
  independent proof that upstream content is trustworthy.

## Verification

- Unit-style shell tests cover stable-tag selection, no-change/no-downgrade,
  SHA512 and metadata updates, and RPM validation.
- A structural YAML test verifies the exact cache/fallback/PR conditions by
  step ID and name. Mutation tests prove it fails when those conditions regress.
- `actionlint` validates both workflow files.
- A live no-op check against the current upstream `v1.43.1` tag must report no
  update.
- The final fallback RPM must still be recognized as
  `squeekboard 1.43.1-1.svampebob1.fc45.x86_64`.
- A real GitHub run must verify cache miss, cache hit, fallback without cache
  save, and PR compilation behavior.
