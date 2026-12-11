# Squeekboard Pinned Builds Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reuse a pinned Squeekboard RPM when its inputs are unchanged, fall back to a committed last-known-good RPM when compilation fails outside PRs, and create reviewed update PRs for newer stable upstream releases.

**Architecture:** Extract version/checksum metadata into a sourced env file, validate RPMs with a shared helper, cache the compiled RPM in the existing build job, and add a separate scheduled updater that changes only the metadata file and opens one persistent automation PR. Shell tests run in a small Ubuntu CI job before the image build.

**Tech Stack:** Bash, GitHub Actions, `actions/cache/restore` and `actions/cache/save`, `git ls-remote`, `curl`, `sha512sum`, RPM, GitHub CLI (`gh`).

**Spec:** `docs/superpowers/specs/2026-12-11-squeekboard-pinned-builds-design.md`

## Global Constraints

- Keep `SQUEEKBOARD_VERSION` and `SQUEEKBOARD_SHA512` explicitly pinned.
- The current pinned values are `1.43.1` and the existing SHA512 in `build-squeekboard-rpm.sh`.
- Pull requests must always compile and must never write the shared RPM cache.
- A fallback RPM must never be saved as a compiled cache entry.
- The updater may only create/update a PR; it must never push to `main`.
- Valid upstream tags match exactly `^[0-9]+\.[0-9]+\.[0-9]+$`; release candidates are ignored.
- Preserve artifact name `squeekboard-rpm`, artifact path `/tmp/rpms/squeekboard-custom.rpm`, and downstream path `files/dnf`.
- Use `/run/host/usr/bin/git` in this environment when `git` is not on `PATH`.

## Review Focus

- **Upstream tag injection:** A tag containing shell metacharacters or path components must never reach a URL, branch name, commit message, or command.
- **Downgrade/race:** A stale updater run must not replace a newer local version with an older upstream tag.
- **Archive substitution:** A 200 response containing an HTML/error page must fail before its digest is written.
- **Fallback/cache confusion:** A failed compile plus local fallback must not poison the cache under the current input key.
- **PR failure masking:** A broken compile on a pull request must fail the workflow and must not use fallback.

---

### Task 1: Pinned metadata, RPM validator, and test harness

**Files:**
- Create: `.github/scripts/squeekboard-release.env`
- Create: `.github/scripts/verify-squeekboard-rpm.sh`
- Create: `tests/squeekboard-scripts-test.sh`
- Modify: `.github/scripts/build-squeekboard-rpm.sh:10-11`

**Interfaces:**
- Consumes: nothing.
- Produces: `squeekboard-release.env` exporting `SQUEEKBOARD_VERSION` and `SQUEEKBOARD_SHA512`; `verify-squeekboard-rpm.sh <rpm-path>` prints one `squeekboard VERSION-RELEASE.ARCH` line and exits 0/1, or exits 2 on wrong usage.

- [ ] **Step 1: Write the failing verifier tests**

Create `tests/squeekboard-scripts-test.sh` with a strict Bash harness and these tests:

```bash
test_valid_rpm_is_accepted() {
    fake_rpm 'squeekboard 1.43.1-1.svampebob1.fc45.x86_64'
    printf rpm > "$tmp/valid.rpm"
    assert_success bash .github/scripts/verify-squeekboard-rpm.sh "$tmp/valid.rpm"
    assert_output_contains 'squeekboard 1.43.1-1.svampebob1.fc45.x86_64'
}

test_wrong_package_is_rejected() {
    fake_rpm 'not-squeekboard 1.0-1.x86_64'
    printf rpm > "$tmp/wrong.rpm"
    assert_failure bash .github/scripts/verify-squeekboard-rpm.sh "$tmp/wrong.rpm"
}

test_missing_file_is_rejected() {
    fake_rpm 'squeekboard 1.43.1-1.svampebob1.fc45.x86_64'
    assert_failure bash .github/scripts/verify-squeekboard-rpm.sh "$tmp/missing.rpm"
}
```

`fake_rpm` creates an executable `rpm` in a temporary `PATH` directory that prints its configured output for `--query --package`. The harness must count failures, print each test name, and exit nonzero on any failure.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/squeekboard-scripts-test.sh`
Expected: FAIL because `.github/scripts/verify-squeekboard-rpm.sh` does not exist.

- [ ] **Step 3: Add pinned metadata and implement the verifier**

Create `.github/scripts/squeekboard-release.env` with the existing pinned values:

```bash
# Exact upstream Squeekboard release. Update via an automated update PR.
SQUEEKBOARD_VERSION="1.43.1"
SQUEEKBOARD_SHA512="7fc32d518af9a204f9ff3597ce9f728c7d981868ddc84e55477bc847c7dfab3771c453a5bcf9f1f1a5d767a57e1e3509e841903bc9653321d6dfe264f3a02300"
```

Implement `verify-squeekboard-rpm.sh` with `set -euo pipefail`, a usage error
(status 2), a non-empty-file check, `rpm --query --package --queryformat
'%{NAME} %{VERSION}-%{RELEASE}.%{ARCH}\n'`, and an exact package-name check for
`squeekboard`.

- [ ] **Step 4: Make the build script consume the metadata file**

In `.github/scripts/build-squeekboard-rpm.sh`, replace the hard-coded
`version`/`revision` block with logic that resolves the script directory,
sources `squeekboard-release.env`, requires both variables, assigns
`version="${SQUEEKBOARD_VERSION}"`, and uses
`sha512sum -c` against a temporary checksum line containing
`SQUEEKBOARD_SHA512`. Keep `revision="1.svampebob1"`.

- [ ] **Step 5: Run the tests and syntax checks**

Run:

```bash
bash tests/squeekboard-scripts-test.sh
bash -n .github/scripts/build-squeekboard-rpm.sh
bash -n .github/scripts/verify-squeekboard-rpm.sh
```

Expected: all tests pass; both syntax checks exit 0.

- [ ] **Step 6: Commit**

```bash
export PATH="/run/host/usr/bin:$PATH"
git add .github/scripts/squeekboard-release.env \
  .github/scripts/verify-squeekboard-rpm.sh \
  .github/scripts/build-squeekboard-rpm.sh \
  tests/squeekboard-scripts-test.sh
git commit -m "refactor: extract pinned squeekboard metadata"
```

---

### Task 2: Upstream release updater script

**Files:**
- Create: `.github/scripts/update-squeekboard-release.sh`
- Modify: `tests/squeekboard-scripts-test.sh`

**Interfaces:**
- Consumes: the metadata format from Task 1.
- Produces: `update-squeekboard-release.sh` with optional environment overrides
  `SQUEEKBOARD_RELEASE_FILE`, `SQUEEKBOARD_GIT_URL`, and
  `SQUEEKBOARD_ARCHIVE_URL_TEMPLATE`. When `GITHUB_OUTPUT` is set, it appends
  `changed=true|false` and `version=<selected>`. It updates the metadata file
  only when a strictly newer stable tag is found.

- [ ] **Step 1: Add failing updater tests**

Add tests that build a temporary bare Git remote and a valid `.tar.bz2` archive:

```bash
test_updater_selects_highest_stable_tag() {
    create_remote_tag v1.42.0
    create_remote_tag v1.43.1
    create_remote_tag v1.43.2
    create_remote_tag v1.44.0-rc1
    run_updater 1.43.1
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.43.2"'
    assert_file_contains "$release_file" "SQUEEKBOARD_SHA512=\"$fixture_sha\""
    assert_file_contains "$github_output" 'changed=true'
    assert_file_contains "$github_output" 'version=1.43.2'
}

test_updater_is_noop_when_current() {
    create_remote_tag v1.43.1
    run_updater 1.43.1
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.43.1"'
    assert_file_contains "$github_output" 'changed=false'
}

test_updater_never_downgrades() {
    create_remote_tag v1.43.1
    run_updater 1.44.0
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.44.0"'
    assert_file_contains "$github_output" 'changed=false'
}

test_updater_rejects_invalid_archive() {
    create_remote_tag v1.43.2
    printf '<html>error</html>' > "$fixture_archive"
    assert_failure run_updater 1.43.1
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.43.1"'
}

test_updater_ignores_non_numeric_tags() {
    create_remote_tag v1.43.1
    create_remote_tag 'v1.43.2;touch-PWNED'
    create_remote_tag v1.44.0-rc1
    run_updater 1.43.1
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.43.1"'
    assert_file_contains "$github_output" 'changed=false'
    assert_file_missing "$tmp/PWNED"
}
```

`run_updater` sets the release-file and archive-template overrides, clears
`GITHUB_OUTPUT`, and invokes the updater with the local bare remote. The fixture
archive template is `file://$tmp/squeekboard-v%s.tar.bz2`.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/squeekboard-scripts-test.sh`
Expected: new updater tests FAIL because the updater script does not exist.

- [ ] **Step 3: Implement the updater script**

Implement `update-squeekboard-release.sh` to:

1. Resolve its default metadata path relative to the script.
2. Require a valid three-component current version.
3. List refs with `git ls-remote --tags --refs "$SQUEEKBOARD_GIT_URL" 'refs/tags/v*'`.
4. Strip `refs/tags/v`, keep `^[0-9]+\.[0-9]+\.[0-9]+$`, and select with `sort -V | tail -n1`.
5. Compare with `sort -V`; exit successfully with `changed=false` when current is equal or newer.
6. Substitute every `%s` in the archive URL template with the selected version.
7. Download with `curl --fail --location --retry 3`, validate with `tar -tjf`, compute SHA512, and require 128 lowercase hex characters.
8. Rewrite exactly one `SQUEEKBOARD_VERSION=` and one `SQUEEKBOARD_SHA512=` line via a temporary file, then atomically replace the metadata file.
9. Emit `changed=true` and `version=<latest>` only when the file changed.

Do not use `eval`, unquoted generated commands, or tag text outside validated numeric components.

- [ ] **Step 4: Run the tests**

Run: `bash tests/squeekboard-scripts-test.sh`
Expected: all tests PASS.

- [ ] **Step 5: Commit**

```bash
export PATH="/run/host/usr/bin:$PATH"
git add .github/scripts/update-squeekboard-release.sh tests/squeekboard-scripts-test.sh
git commit -m "feat: detect new squeekboard releases"
```

---

### Task 3: Cached build with PR-safe fallback

**Files:**
- Modify: `.github/workflows/build.yml:17-37`
- Add to Git: `files/packages/squeekboard-custom.rpm`

**Interfaces:**
- Consumes: metadata and validator from Task 1.
- Produces: build job output artifact `squeekboard-rpm` from exactly one of the
  `cached`, `compiled`, or `fallback` paths; job summary records the source and
  RPM metadata.

- [ ] **Step 1: Add a failing CI test job**

Add a `test-scripts` job on `ubuntu-latest` that checks out the repository and
runs `bash tests/squeekboard-scripts-test.sh`. Make `build-squeekboard` depend
on it. This is the failing integration point until the test scripts are committed
and validated in the workflow.

- [ ] **Step 2: Add cache restore and validation**

In `build-squeekboard`, after checkout:

- Restore `/tmp/rpms/squeekboard-custom.rpm` with
  `actions/cache/restore@v4` for non-PR events, using key
  `${{ runner.os }}-${{ runner.arch }}-squeekboard-${{ hashFiles('.github/scripts/build-squeekboard-rpm.sh', '.github/scripts/squeekboard-release.env', '.github/workflows/build.yml') }}`.
- Skip restore entirely on `pull_request`.
- When `cache-hit == 'true'`, run
  `bash .github/scripts/verify-squeekboard-rpm.sh /tmp/rpms/squeekboard-custom.rpm`.
  On failure, delete the file and fail with an error naming the cache key and
  instructing the user to delete the cache.

- [ ] **Step 3: Gate compilation and preserve PR failures**

Set the compile step ID to `compile`, use the same cache key/input hash, and run
only when:

```yaml
if: ${{ github.event_name == 'pull_request' || steps.rpm-cache.outputs.cache-hit != 'true' }}
```

Set `continue-on-error: ${{ github.event_name != 'pull_request' }}`.

- [ ] **Step 4: Add fallback and cache save**

Add a fallback step for
`${{ github.event_name != 'pull_request' && steps.compile.outcome == 'failure' }}` that:

- verifies `files/packages/squeekboard-custom.rpm` with the shared validator;
- copies it to `/tmp/rpms/squeekboard-custom.rpm`;
- emits `::warning::` with the RPM metadata and that last-known-good was used.

Save the cache with `actions/cache/save@v4` only when all are true:

```yaml
if: ${{ github.event_name != 'pull_request' && steps.compile.outcome == 'success' && steps.rpm-cache.outputs.cache-hit != 'true' }}
```

- [ ] **Step 5: Record source and preserve downstream contract**

Before artifact upload, verify the selected RPM and append a summary containing
`cached`, `compiled`, or `fallback` plus validator output. Keep the existing
upload name/path and `if-no-files-found: error`.

Add static assertions to `tests/squeekboard-scripts-test.sh` that read
`.github/workflows/build.yml` and prove the safety-critical conditions are
present: PR compilation cannot continue on error, fallback is gated on
`compile.outcome == 'failure'` and non-PR, and cache save is gated on
`compile.outcome == 'success'` and non-PR.

Track the existing fallback binary:

```bash
export PATH="/run/host/usr/bin:$PATH"
git add files/packages/squeekboard-custom.rpm
```

- [ ] **Step 6: Validate workflows and tests**

Run:

```bash
bash tests/squeekboard-scripts-test.sh
bash -n .github/scripts/*.sh
```

Download a current `actionlint` release into `/tmp/opencode` and run it against
`.github/workflows/build.yml`. Expected: tests pass and actionlint reports no
errors.

- [ ] **Step 7: Commit**

```bash
export PATH="/run/host/usr/bin:$PATH"
git add .github/workflows/build.yml files/packages/squeekboard-custom.rpm \
  tests/squeekboard-scripts-test.sh
git commit -m "feat: cache squeekboard builds with fallback"
```

---

### Task 4: Scheduled update PR workflow

**Files:**
- Create: `.github/workflows/update-squeekboard.yml`
- Modify: `.github/workflows/build.yml` push trigger

**Interfaces:**
- Consumes: updater script from Task 2 and `steps.update.outputs.changed` /
  `steps.update.outputs.version`.
- Produces: one open PR from `automation/squeekboard-update` to `main` with a
  metadata-only change.

- [ ] **Step 1: Create the update workflow**

Add daily schedule (for example `17 4 * * *`) and `workflow_dispatch`.
Set `permissions: contents: write` and `pull-requests: write`; add concurrency
`update-squeekboard` with `cancel-in-progress: true`.

The job checks out with `actions/checkout@v6`, runs the updater with
`id: update`, and when `changed == 'true'`:

- exits successfully with a summary when no update exists;
- configures a bot Git identity;
- switches to `automation/squeekboard-update`;
- commits only `.github/scripts/squeekboard-release.env`;
- force-pushes the branch;
- finds an open PR by head branch;
- creates or edits that PR with title
  `chore: update squeekboard to ${NEW_VERSION}` and a body containing version,
  source URL, and SHA512;
- passes `GH_TOKEN: ${{ github.token }}` to `gh`.

- [ ] **Step 2: Prevent duplicate automation-branch builds**

In `build.yml`, add `branches-ignore: [automation/squeekboard-update]` to the
existing `push` trigger while preserving `paths-ignore` and pull-request
behavior.

- [ ] **Step 3: Validate workflows**

Add static assertions to `tests/squeekboard-scripts-test.sh` that
`update-squeekboard.yml` contains the restricted permissions, a schedule and
manual dispatch, and no `git push` of `main`. Run actionlint against both
workflow files. Expected: all assertions and actionlint pass.

- [ ] **Step 4: Commit**

```bash
export PATH="/run/host/usr/bin:$PATH"
git add .github/workflows/update-squeekboard.yml .github/workflows/build.yml \
  tests/squeekboard-scripts-test.sh
git commit -m "ci: open PRs for new squeekboard releases"
```

---

### Task 5: End-to-end verification and live no-op check

**Files:**
- No new files; verify all changed files.

**Interfaces:**
- Consumes: all prior tasks.
- Produces: evidence that cache/fallback/update behavior matches the spec.

- [ ] **Step 1: Run all local checks**

```bash
bash tests/squeekboard-scripts-test.sh
bash -n .github/scripts/*.sh
/run/host/usr/bin/git diff --check
```

Expected: tests pass, syntax checks pass, and no whitespace errors.

- [ ] **Step 2: Verify the fallback RPM**

```bash
bash .github/scripts/verify-squeekboard-rpm.sh files/packages/squeekboard-custom.rpm
```

Expected exact output:
`squeekboard 1.43.1-1.svampebob1.fc45.x86_64`

- [ ] **Step 3: Run a live no-op updater check**

Copy the metadata file to `/tmp/opencode`, point `SQUEEKBOARD_RELEASE_FILE` at
the copy, set a temporary `GITHUB_OUTPUT`, and run the updater against the real
GitLab URL. Expected: `changed=false`, `version=1.43.1`, and no metadata change.

- [ ] **Step 4: Review the final diff**

Inspect `git diff HEAD~4..HEAD`, confirm the cache key includes all three input
files, confirm PR paths cannot execute cache save, and confirm neither workflow
pushes directly to `main`.

- [ ] **Step 5: Report remaining CI-only verification**

List the checks that require GitHub Actions after pushing:

- first scheduled/push run is a cache miss and compiles;
- next identical run is a cache hit;
- forced compile failure outside PR uses fallback and does not save cache;
- forced compile failure in PR fails without fallback;
- update PR compiles and updates the same PR on repeated runs;
- both BlueBuild recipes install the selected RPM.
