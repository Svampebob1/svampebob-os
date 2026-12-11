#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
release_file="${SQUEEKBOARD_RELEASE_FILE:-${script_dir}/squeekboard-release.env}"
git_url="${SQUEEKBOARD_GIT_URL:-https://gitlab.gnome.org/World/Phosh/squeekboard.git}"
archive_template="${SQUEEKBOARD_ARCHIVE_URL_TEMPLATE:-https://gitlab.gnome.org/World/Phosh/squeekboard/-/archive/v%s/squeekboard-v%s.tar.bz2}"
semver_regex='^[0-9]+\.[0-9]+\.[0-9]+$'

fail() {
    echo "FEIL: $*" >&2
    exit 1
}

emit_output() {
    if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
        printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
    fi
}

[[ -f "$release_file" ]] || fail "Finner ikke metadatafilen: ${release_file}"

# shellcheck source=/dev/null
source "$release_file"

current_version="${SQUEEKBOARD_VERSION:-}"
[[ "$current_version" =~ $semver_regex ]] ||
    fail "Ugyldig SQUEEKBOARD_VERSION i ${release_file}: '${current_version}'"

if ! refs="$(git ls-remote --tags --refs "$git_url" 'refs/tags/v*')"; then
    fail "Kunne ikke hente tagger fra ${git_url}"
fi

latest_version="$(
    printf '%s\n' "$refs" |
        awk '{print $2}' |
        sed 's#^refs/tags/v##' |
        grep -E "$semver_regex" |
        LC_ALL=C sort -V |
        tail -n 1 ||
        true
)"

[[ -n "$latest_version" ]] ||
    fail "Fant ingen stabile vMAJOR.MINOR.PATCH-tagger i ${git_url}"

highest_version="$(
    printf '%s\n%s\n' "$current_version" "$latest_version" |
        LC_ALL=C sort -V |
        tail -n 1
)"

if [[ "$latest_version" == "$current_version" || "$highest_version" != "$latest_version" ]]; then
    emit_output changed false
    emit_output version "$current_version"
    echo "Ingen nyere stabil Squeekboard-versjon (gjeldende: ${current_version}, nyeste: ${latest_version})"
    exit 0
fi

archive_url="${archive_template//%s/$latest_version}"
work_dir="$(mktemp -d "${TMPDIR:-/tmp}/squeekboard-update.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT
archive="${work_dir}/squeekboard-v${latest_version}.tar.bz2"

echo "Oppdaget Squeekboard ${latest_version}; henter ${archive_url}"
curl --fail --location --retry 3 --silent --show-error \
    --output "$archive" \
    "$archive_url"

if ! tar -tjf "$archive" >/dev/null; then
    fail "Nedlastet arkiv er ikke en gyldig tar.bz2-fil: ${archive_url}"
fi

new_sha512="$(sha512sum "$archive" | awk '{print $1}')"
[[ "$new_sha512" =~ ^[0-9a-f]{128}$ ]] ||
    fail "Ugyldig SHA512 beregnet for ${archive_url}"

updated_file="$(mktemp "${release_file}.XXXXXX")"
chmod 0644 "$updated_file"
version_count=0
sha_count=0

while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
    SQUEEKBOARD_VERSION=*)
        printf 'SQUEEKBOARD_VERSION="%s"\n' "$latest_version"
        version_count=$((version_count + 1))
        ;;
    SQUEEKBOARD_SHA512=*)
        printf 'SQUEEKBOARD_SHA512="%s"\n' "$new_sha512"
        sha_count=$((sha_count + 1))
        ;;
    *)
        printf '%s\n' "$line"
        ;;
    esac
done <"$release_file" >"$updated_file"

if ((version_count != 1 || sha_count != 1)); then
    rm -f "$updated_file"
    fail "Forventet nøyaktig én versjonslinje og én SHA512-linje i ${release_file}"
fi

mv -- "$updated_file" "$release_file"

emit_output changed true
emit_output version "$latest_version"
echo "Oppdaterte Squeekboard fra ${current_version} til ${latest_version}"
