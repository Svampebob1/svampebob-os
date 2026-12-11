#!/usr/bin/env bash
set -euo pipefail

semver_regex='^[0-9]+\.[0-9]+\.[0-9]+$'

if (($# != 2)); then
    echo "Bruk: $0 <baseversjon> <kandidatversjon>" >&2
    exit 2
fi

base_version="$1"
candidate_version="$2"

if [[ ! "$base_version" =~ $semver_regex ]]; then
    echo "FEIL: Ugyldig baseversjon: '${base_version}'" >&2
    exit 1
fi

if [[ ! "$candidate_version" =~ $semver_regex ]]; then
    echo "FEIL: Ugyldig kandidatversjon: '${candidate_version}'" >&2
    exit 1
fi

if [[ "$candidate_version" == "$base_version" ]]; then
    echo same
    exit 0
fi

highest_version="$(
    printf '%s\n%s\n' "$base_version" "$candidate_version" |
        LC_ALL=C sort -V |
        tail -n 1
)"

if [[ "$highest_version" == "$candidate_version" ]]; then
    echo newer
else
    echo older
fi
