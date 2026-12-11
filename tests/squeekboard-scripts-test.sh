#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

if ! command -v git >/dev/null 2>&1 && [[ -x /run/host/usr/bin/git ]]; then
    export PATH="/run/host/usr/bin:$PATH"
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/squeekboard-scripts.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

tests=(
    test_valid_rpm_is_accepted
    test_wrong_package_is_rejected
    test_missing_file_is_rejected
    test_version_comparison
    test_updater_selects_highest_stable_tag
    test_updater_is_noop_when_current
    test_updater_never_downgrades
    test_updater_rejects_invalid_archive
    test_updater_ignores_non_numeric_tags
    test_workflow_structure_guard
)
failures=0
last_output=""

fake_rpm() {
    mkdir -p "$test_tmp/bin"
    cat >"$test_tmp/bin/rpm" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${FAKE_RPM_OUTPUT:?}"
SH
    chmod +x "$test_tmp/bin/rpm"
    export FAKE_RPM_OUTPUT="$1"
    export PATH="$test_tmp/bin:$original_path"
}

assert_success() {
    local status
    set +e
    last_output="$("$@" 2>&1)"
    status=$?
    set -e
    if ((status != 0)); then
        printf '  expected success, got status %d\n%s\n' "$status" "$last_output"
        return 1
    fi
}

assert_failure() {
    local status
    set +e
    last_output="$("$@" 2>&1)"
    status=$?
    set -e
    if ((status == 0)); then
        printf '  expected failure, got success\n%s\n' "$last_output"
        return 1
    fi
    if ((status == 127)); then
        printf '  expected behavior, but command was not found\n%s\n' "$last_output"
        return 1
    fi
}

assert_output_contains() {
    local expected="$1"
    if [[ "$last_output" != *"$expected"* ]]; then
        printf '  expected output to contain: %s\n  actual: %s\n' "$expected" "$last_output"
        return 1
    fi
}

assert_file_contains() {
    local file="$1"
    local expected="$2"
    if [[ ! -f "$file" ]] || ! grep -Fq -- "$expected" "$file"; then
        printf '  expected %s to contain: %s\n' "$file" "$expected"
        return 1
    fi
}

assert_file_missing() {
    local file="$1"
    if [[ -e "$file" ]]; then
        printf '  expected file to be missing: %s\n' "$file"
        return 1
    fi
}

assert_file_mode() {
    local file="$1"
    local expected="$2"
    local actual
    actual="$(stat -c '%a' "$file")"
    if [[ "$actual" != "$expected" ]]; then
        printf '  expected %s to have mode %s, got %s\n' "$file" "$expected" "$actual"
        return 1
    fi
}

assert_file_not_contains() {
    local file="$1"
    local unexpected="$2"
    if [[ -f "$file" ]] && grep -Fq -- "$unexpected" "$file"; then
        printf '  expected %s not to contain: %s\n' "$file" "$unexpected"
        return 1
    fi
}

init_remote() {
    mkdir -p "$test_tmp/git-template"
    git init -q --bare --template="$test_tmp/git-template" "$test_tmp/remote.git"
    git init -q --template="$test_tmp/git-template" "$test_tmp/work"
    git -C "$test_tmp/work" config user.name Test
    git -C "$test_tmp/work" config user.email test@example.invalid
    printf seed >"$test_tmp/work/seed"
    git -C "$test_tmp/work" add seed
    git -C "$test_tmp/work" commit -qm seed
    git -C "$test_tmp/work" remote add origin "$test_tmp/remote.git"
}

create_remote_tag() {
    local tag="$1"
    git -C "$test_tmp/work" tag "$tag"
    git -C "$test_tmp/work" push -q origin "refs/tags/${tag}"
}

create_fixture_archive() {
    local version="$1"
    mkdir -p "$test_tmp/archive"
    printf 'fixture %s\n' "$version" >"$test_tmp/archive/version"
    tar -cjf "$test_tmp/squeekboard-v${version}.tar.bz2" \
        -C "$test_tmp/archive" version
    fixture_sha="$(sha512sum "$test_tmp/squeekboard-v${version}.tar.bz2" |
        awk '{print $1}')"
}

write_release_file() {
    local version="$1"
    local sha="${2:-$(printf 'a%.0s' {1..128})}"
    cat >"$release_file" <<EOF
# Test metadata
SQUEEKBOARD_VERSION="${version}"
SQUEEKBOARD_SHA512="${sha}"
EOF
}

run_updater() {
    local current_version="$1"
    write_release_file "$current_version"
    : >"$github_output"
    SQUEEKBOARD_RELEASE_FILE="$release_file" \
        SQUEEKBOARD_GIT_URL="$test_tmp/remote.git" \
        SQUEEKBOARD_ARCHIVE_URL_TEMPLATE="file://$test_tmp/squeekboard-v%s.tar.bz2" \
        GITHUB_OUTPUT="$github_output" \
        bash .github/scripts/update-squeekboard-release.sh
}

test_valid_rpm_is_accepted() {
    fake_rpm 'squeekboard 1.43.1-1.svampebob1.fc45.x86_64'
    printf rpm >"$test_tmp/valid.rpm"
    assert_success bash .github/scripts/verify-squeekboard-rpm.sh "$test_tmp/valid.rpm"
    assert_output_contains 'squeekboard 1.43.1-1.svampebob1.fc45.x86_64'
}

test_wrong_package_is_rejected() {
    fake_rpm 'not-squeekboard 1.0-1.x86_64'
    printf rpm >"$test_tmp/wrong.rpm"
    assert_failure bash .github/scripts/verify-squeekboard-rpm.sh "$test_tmp/wrong.rpm"
}

test_missing_file_is_rejected() {
    fake_rpm 'squeekboard 1.43.1-1.svampebob1.fc45.x86_64'
    assert_failure bash .github/scripts/verify-squeekboard-rpm.sh "$test_tmp/missing.rpm"
}

test_version_comparison() {
    assert_success bash .github/scripts/compare-squeekboard-versions.sh 1.43.1 1.44.0
    assert_output_contains newer
    assert_success bash .github/scripts/compare-squeekboard-versions.sh 1.43.1 1.43.1
    assert_output_contains same
    assert_success bash .github/scripts/compare-squeekboard-versions.sh 1.44.0 1.43.1
    assert_output_contains older
    assert_failure bash .github/scripts/compare-squeekboard-versions.sh 1.44.0 nope
}

test_updater_selects_highest_stable_tag() {
    init_remote
    create_remote_tag v1.42.0
    create_remote_tag v1.43.1
    create_remote_tag v1.43.2
    create_remote_tag v1.44.0-rc1
    create_fixture_archive 1.43.2
    release_file="$test_tmp/release.env"
    github_output="$test_tmp/github-output"
    assert_success run_updater 1.43.1
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.43.2"'
    assert_file_contains "$release_file" "SQUEEKBOARD_SHA512=\"$fixture_sha\""
    assert_file_contains "$github_output" 'changed=true'
    assert_file_contains "$github_output" 'version=1.43.2'
    assert_file_mode "$release_file" 644
}

test_updater_is_noop_when_current() {
    init_remote
    create_remote_tag v1.43.1
    create_fixture_archive 1.43.1
    release_file="$test_tmp/release.env"
    github_output="$test_tmp/github-output"
    assert_success run_updater 1.43.1
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.43.1"'
    assert_file_contains "$github_output" 'changed=false'
    assert_file_contains "$github_output" 'version=1.43.1'
}

test_updater_never_downgrades() {
    init_remote
    create_remote_tag v1.43.1
    create_fixture_archive 1.44.0
    release_file="$test_tmp/release.env"
    github_output="$test_tmp/github-output"
    assert_success run_updater 1.44.0
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.44.0"'
    assert_file_contains "$github_output" 'changed=false'
    assert_file_contains "$github_output" 'version=1.44.0'
}

test_updater_rejects_invalid_archive() {
    init_remote
    create_remote_tag v1.43.2
    printf '<html>error</html>' >"$test_tmp/squeekboard-v1.43.2.tar.bz2"
    release_file="$test_tmp/release.env"
    github_output="$test_tmp/github-output"
    assert_failure run_updater 1.43.1
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.43.1"'
}

test_updater_ignores_non_numeric_tags() {
    init_remote
    create_remote_tag v1.43.1
    create_remote_tag 'v1.43.2;touch-PWNED'
    create_remote_tag v1.44.0-rc1
    create_fixture_archive 1.43.1
    release_file="$test_tmp/release.env"
    github_output="$test_tmp/github-output"
    assert_success run_updater 1.43.1
    assert_file_contains "$release_file" 'SQUEEKBOARD_VERSION="1.43.1"'
    assert_file_contains "$github_output" 'changed=false'
    assert_file_missing "$tmp/PWNED"
    assert_file_missing "$repo_root/PWNED"
}

test_workflow_structure_guard() {
    assert_success python3 tests/workflow-safety-test.py

    mkdir -p "$test_tmp/repo"
    cp -a .github "$test_tmp/repo/.github"
    python3 - "$test_tmp/repo/.github/workflows/build.yml" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text()
old = "continue-on-error: ${{ github.event_name != 'pull_request' }}"
if old not in text:
    raise SystemExit("mutation target not found")
path.write_text(text.replace(old, "continue-on-error: true", 1))
PY
    assert_failure python3 tests/workflow-safety-test.py "$test_tmp/repo"

    mkdir -p "$test_tmp/repo-fallback"
    cp -a .github "$test_tmp/repo-fallback/.github"
    python3 - "$test_tmp/repo-fallback/.github/workflows/build.yml" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text()
old = "if: ${{ github.event_name != 'pull_request' && steps.compile.outcome == 'failure' }}"
if old not in text:
    raise SystemExit("fallback mutation target not found")
path.write_text(text.replace(old, "if: ${{ always() }}", 1))
PY
    assert_failure python3 tests/workflow-safety-test.py "$test_tmp/repo-fallback"

    mkdir -p "$test_tmp/repo-checkout"
    cp -a .github "$test_tmp/repo-checkout/.github"
    python3 - "$test_tmp/repo-checkout/.github/workflows/update-squeekboard.yml" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text()
old = "          ref: main\n"
if old not in text:
    raise SystemExit("checkout ref mutation target not found")
path.write_text(text.replace(old, "          ref: feature\n", 1))
PY
    assert_failure python3 tests/workflow-safety-test.py "$test_tmp/repo-checkout"
}

original_path="$PATH"
for test_name in "${tests[@]}"; do
    printf 'TEST: %s\n' "$test_name"
    test_tmp="$tmp/$test_name"
    mkdir -p "$test_tmp"
    PATH="$original_path"
    set +e
    (
        set -e
        "$test_name"
    )
    status=$?
    set -e
    if ((status == 0)); then
        printf 'PASS: %s\n' "$test_name"
    else
        printf 'FAIL: %s\n' "$test_name"
        failures=$((failures + 1))
    fi
done

if ((failures > 0)); then
    printf '\n%d test(s) failed\n' "$failures"
    exit 1
fi

printf '\nAll %d tests passed\n' "${#tests[@]}"
