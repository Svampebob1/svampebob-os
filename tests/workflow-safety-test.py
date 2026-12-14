#!/usr/bin/env python3
from __future__ import annotations

import re
import sys
from pathlib import Path
from typing import Any

import yaml


def load_yaml(path: Path) -> dict[str, Any]:
    with path.open(encoding="utf-8") as handle:
        data = yaml.load(handle, Loader=yaml.BaseLoader)
    if not isinstance(data, dict):
        raise SystemExit(f"{path} did not contain a YAML mapping")
    return data


def normalized_expression(value: str) -> str:
    value = " ".join(value.split())
    value = re.sub(r"^\$\{\{\s*", "", value)
    value = re.sub(r"\s*\}\}$", "", value)
    return value


def step_by_id(steps: list[dict[str, Any]], step_id: str) -> dict[str, Any]:
    for step in steps:
        if step.get("id") == step_id:
            return step
    raise SystemExit(f"Fant ikke workflow-steg med id={step_id}")


def step_by_name(steps: list[dict[str, Any]], name: str) -> dict[str, Any]:
    for step in steps:
        if step.get("name") == name:
            return step
    raise SystemExit(f"Fant ikke workflow-steg med navn={name}")


def main() -> int:
    root = (
        Path(sys.argv[1]).resolve()
        if len(sys.argv) > 1
        else Path(__file__).resolve().parents[1]
    )
    build = load_yaml(root / ".github/workflows/build.yml")
    update = load_yaml(root / ".github/workflows/update-squeekboard.yml")
    errors: list[str] = []

    def check(condition: bool, message: str) -> None:
        if not condition:
            errors.append(message)

    build_jobs = build["jobs"]
    check("test-scripts" in build_jobs, "build.yml mangler test-scripts-jobben")

    build_steps = build_jobs["build-squeekboard"]["steps"]
    restore = step_by_id(build_steps, "rpm-cache")
    compile_step = step_by_id(build_steps, "compile")
    fallback = step_by_name(build_steps, "Bruk lokal reserve-RPM")
    save = step_by_name(build_steps, "Lagre fersk Squeekboard-RPM i cache")

    check(
        normalized_expression(restore.get("if", ""))
        == "github.event_name != 'pull_request'",
        "cache restore må være deaktivert på pull requests",
    )
    check(
        normalized_expression(compile_step.get("if", ""))
        == "github.event_name == 'pull_request' || steps.rpm-cache.outputs.cache-hit != 'true'",
        "kompilering må alltid kjøre på PR og ellers bare ved cache-miss",
    )
    check(
        normalized_expression(compile_step.get("continue-on-error", ""))
        == "github.event_name != 'pull_request'",
        "continue-on-error må være false på pull requests",
    )
    check(
        normalized_expression(fallback.get("if", ""))
        == "github.event_name != 'pull_request' && steps.compile.outcome == 'failure'",
        "reserve må bare brukes utenfor PR etter kompileringsfeil",
    )
    check(
        normalized_expression(save.get("if", ""))
        == "github.event_name != 'pull_request' && steps.compile.outcome == 'success' && steps.rpm-cache.outputs.cache-hit != 'true'",
        "cache save må bare skje etter fersk, vellykket kompilering utenfor PR",
    )
    check(
        re.fullmatch(
            r"actions/cache/save@v\d+(?:\.\d+\.\d+)?",
            save.get("uses", ""),
        )
        is not None,
        "cache save-action er feil",
    )
    check(
        re.fullmatch(
            r"actions/cache/restore@v\d+(?:\.\d+\.\d+)?",
            restore.get("uses", ""),
        )
        is not None,
        "cache restore-action er feil",
    )

    restore_key = restore.get("with", {}).get("key", "")
    save_key = save.get("with", {}).get("key", "")
    check(restore_key == save_key, "cache restore og save må bruke samme nøkkel")
    for input_file in (
        ".github/scripts/build-squeekboard-rpm.sh",
        ".github/scripts/squeekboard-release.env",
        ".github/workflows/build.yml",
    ):
        check(input_file in restore_key, f"cache-nøkkelen mangler {input_file}")

    test_steps = build_jobs["test-scripts"]["steps"]
    test_runs = "\n".join(step.get("run", "") for step in test_steps)
    check(
        "bash tests/squeekboard-scripts-test.sh" in test_runs,
        "test-scripts-jobben kjører ikke testharnessen",
    )
    push_config = build["on"]["push"]
    check(
        "automation/squeekboard-update" in push_config.get("branches-ignore", []),
        "build.yml må ignorere pushes til automasjonsbranchen",
    )

    check("schedule" in update["on"], "oppdateringsworkflowen mangler schedule")
    check(
        "workflow_dispatch" in update["on"],
        "oppdateringsworkflowen mangler workflow_dispatch",
    )
    check(
        update.get("permissions", {}).get("contents") == "write",
        "oppdateringsworkflowen mangler contents: write",
    )
    check(
        update.get("permissions", {}).get("pull-requests") == "write",
        "oppdateringsworkflowen mangler pull-requests: write",
    )

    update_steps = update["jobs"]["update"]["steps"]
    checkout = step_by_name(update_steps, "Hent repository")
    checkout_inputs = checkout.get("with", {})
    check(
        checkout_inputs.get("ref") == "main",
        "oppdateringsworkflowen må alltid sjekke ut main",
    )
    check(
        checkout_inputs.get("fetch-depth") == "0",
        "oppdateringsworkflowen trenger full historikk for recheck mot main",
    )
    check(
        checkout_inputs.get("token")
        == "${{ secrets.SQUEEKBOARD_UPDATE_TOKEN || github.token }}",
        "oppdateringsworkflowen må bruke valgfri PAT med github.token-fallback",
    )

    update_step = step_by_id(update_steps, "update")
    check(
        "update-squeekboard-release.sh" in update_step.get("run", ""),
        "oppdateringssteget kjører ikke oppdateringsscriptet",
    )
    update_runs = "\n".join(step.get("run", "") for step in update_steps)
    check(
        "git fetch --no-tags origin main" in update_runs,
        "oppdateringsjobben må hente main på nytt før branch og PR",
    )
    check(
        "compare-squeekboard-versions.sh" in update_runs,
        "oppdateringsjobben må sammenligne mot main før push",
    )
    check(
        'git switch -C "$branch" origin/main' in update_runs,
        "automasjonsbranchen må baseres på origin/main",
    )
    check(
        'git push --force origin "$branch"' in update_runs,
        "oppdateringsjobben må force-pushe den faste automasjonsbranchen",
    )
    check(
        "automation/squeekboard-update" in update_runs,
        "oppdateringsjobben mangler fast automasjonsbranch",
    )
    for command in ("gh pr create", "gh pr edit", "gh pr close"):
        check(command in update_runs, f"oppdateringsjobben mangler '{command}'")
    gh_steps = [
        step for step in update_steps if "gh pr " in step.get("run", "")
    ]
    check(
        all(
            step.get("env", {}).get("GH_TOKEN")
            == "${{ secrets.SQUEEKBOARD_UPDATE_TOKEN || github.token }}"
            for step in gh_steps
        ),
        "gh-kommandoene mangler PAT/Token-konfigurasjon",
    )
    forbidden_push = re.search(
        r"\bgit\s+push\b[^\n]*\b(?:HEAD:)?(?:refs/heads/)?main\b",
        update_runs,
    )
    check(
        forbidden_push is None,
        "oppdateringsworkflowen må aldri pushe til main",
    )

    if errors:
        for error in errors:
            print(f"FAIL: {error}", file=sys.stderr)
        return 1

    print("Workflow-strukturen tilfredsstiller sikkerhetsinvariantene")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
