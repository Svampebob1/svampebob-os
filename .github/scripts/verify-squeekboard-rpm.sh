#!/usr/bin/env bash
set -euo pipefail

if (($# != 1)); then
    echo "Bruk: $0 <sti-til-rpm>" >&2
    exit 2
fi

rpm_path="$1"

if [[ ! -s "$rpm_path" ]]; then
    echo "FEIL: RPM-filen finnes ikke eller er tom: ${rpm_path}" >&2
    exit 1
fi

if ! metadata=$(rpm --query --package \
    --queryformat '%{NAME} %{VERSION}-%{RELEASE}.%{ARCH}\n' \
    "$rpm_path" 2>&1); then
    echo "FEIL: Kunne ikke lese RPM-metadata fra ${rpm_path}:" >&2
    echo "$metadata" >&2
    exit 1
fi

read -r package_name _ <<<"$metadata"

if [[ "$package_name" != "squeekboard" ]]; then
    echo "FEIL: Forventet pakken 'squeekboard', fant '${package_name}' i ${rpm_path}" >&2
    exit 1
fi

printf '%s\n' "$metadata"
