#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/squeekboard-scripts.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

tests=(
    test_valid_rpm_is_accepted
    test_wrong_package_is_rejected
    test_missing_file_is_rejected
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

original_path="$PATH"
for test_name in "${tests[@]}"; do
    printf 'TEST: %s\n' "$test_name"
    test_tmp="$tmp/$test_name"
    mkdir -p "$test_tmp"
    PATH="$original_path"
    if "$test_name"; then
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
