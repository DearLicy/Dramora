"""Fail closed unless an authorized maintainer records every release check."""

import json
import os
import re
import sys

CHECKS = (
    "startup-navigation-accessibility",
    "home-discovery-search",
    "details-episodes-and-playback",
    "auth-profile-and-interactions",
    "history-favorites-and-settings",
    "downloads-offline-and-background",
    "updates-deep-links-and-announcements",
    "web-preview",
    "android-signed-install-upgrade",
    "ios-install-and-smoke",
    "full-feature-inventory",
)

SHA = re.compile(r"[0-9a-f]{40}")
CANDIDATE = re.compile(r"Candidate run: `([1-9][0-9]*)`")
ARTIFACT_HASH = re.compile(r"(APK|IPA) SHA256: `([0-9a-f]{64})`")
REPORT = re.compile(r"Full SHA: `([0-9a-f]{40})`")
PASS = re.compile(
    r"- \[x\] ([a-z0-9-]+): reviewer=([^;\r\n]+); evidence=(\S.*)"
)


def verify(issue: dict, expected_sha: str, run_id: str) -> dict[str, str]:
    """Check the maintainer attestation's exact revision and required rows."""
    if not SHA.fullmatch(expected_sha):
        raise ValueError("The expected SHA must be a full Git commit SHA")
    if "pull_request" in issue or issue.get("state") != "closed":
        raise ValueError("Release evidence must be a closed issue, not a PR")
    opener = (issue.get("user") or {}).get("login")
    closer = (issue.get("closed_by") or {}).get("login")
    if issue.get("author_association") != "OWNER" or not opener or closer != opener:
        raise ValueError("The repository owner must author and close the issue")
    body = issue.get("body")
    if not isinstance(body, str):
        raise ValueError("Release evidence is missing")
    lines = [line.strip() for line in body.splitlines()]
    commits = [m.group(1) for line in lines if (m := REPORT.fullmatch(line))]
    if commits != [expected_sha]:
        raise ValueError("Release evidence does not match this exact commit")

    candidates = [m.group(1) for line in lines if (m := CANDIDATE.fullmatch(line))]
    if candidates != [run_id]:
        raise ValueError("The attestation does not identify the tested artifact run")

    hashes = {}
    for line in lines:
        if match := ARTIFACT_HASH.fullmatch(line):
            platform, digest = match.groups()
            if platform in hashes:
                raise ValueError("Duplicate reviewed package SHA256")
            hashes[platform] = digest
    if set(hashes) != {"APK", "IPA"}:
        raise ValueError("Record SHA256 for both reviewed packages")

    passed = {}
    for line in lines:
        match = PASS.fullmatch(line)
        if match:
            check, reviewer, evidence = match.groups()
            if check in passed or not reviewer.strip():
                raise ValueError("Release evidence has an invalid or duplicate row")
            if re.search(r"\b(?:fail(?:ed)?|skip(?:ped)?|pending|unverified|todo)\b",
                         evidence, re.IGNORECASE):
                raise ValueError("Release evidence includes a non-passing result")
            if not re.search(r"https://[^\s)]+", evidence):
                raise ValueError("Each check must include a link to its evidence")
            passed[check] = reviewer.strip().casefold()

    missing = set(CHECKS) - passed.keys()
    if missing:
        raise ValueError("Missing PASS evidence: " + ", ".join(sorted(missing)))
    if len({passed[check] for check in CHECKS}) < 2:
        raise ValueError("At least two independent reviewers must be recorded")
    return hashes


def verify_candidate(run: dict, jobs: dict, expected_sha: str, repo: str) -> None:
    """Only promote successful artifacts from this workflow/repository/revision."""
    expected = {
        "head_sha": expected_sha,
        "head_branch": "main",
        "event": "workflow_dispatch",
        "conclusion": "success",
        "path": ".github/workflows/build.yaml",
    }
    if any(run.get(key) != value for key, value in expected.items()):
        raise ValueError("Candidate run is not a successful main-branch build of the exact SHA")
    if (run.get("repository") or {}).get("full_name") != repo:
        raise ValueError("The candidate run is not from this repository")
    if (run.get("head_repository") or {}).get("full_name") != repo:
        raise ValueError("The candidate run does not build the same repository")
    results = {job["name"]: job["conclusion"] for job in jobs["jobs"]}
    for name in ("validate", "build-web", "build-android", "build-ios"):
        if results.get(name) != "success":
            raise ValueError(f"The candidate did not pass {name}")


def verify_live_main(ref_output: str, expected_sha: str) -> None:
    """Require exactly the tested SHA as the current remote main head."""
    if not SHA.fullmatch(expected_sha):
        raise ValueError("The expected SHA must be a full Git commit SHA")
    if ref_output.splitlines() != [f"{expected_sha}\trefs/heads/main"]:
        raise ValueError("Remote main no longer matches the tested candidate; retest main")


def main() -> int:
    try:
        mode, sha = sys.argv[1:3]
        if mode == "report":
            hashes = verify(json.load(sys.stdin), sha, sys.argv[3])
            if output := os.environ.get("GITHUB_OUTPUT"):
                with open(output, "a", encoding="utf-8") as destination:
                    for platform, digest in hashes.items():
                        print(f"{platform.lower()}_sha256={digest}", file=destination)
        elif mode == "live-main":
            verify_live_main(sys.stdin.read(), sha)
        elif mode == "candidate":
            with open(sys.argv[4], encoding="utf-8") as run:
                with open(sys.argv[5], encoding="utf-8") as jobs:
                    verify_candidate(json.load(run), json.load(jobs), sha, sys.argv[3])
        else:
            raise ValueError("Unknown release verification mode")
    except (IndexError, KeyError, OSError, TypeError, ValueError) as error:
        print(f"Release gate rejected the report: {error}", file=sys.stderr)
        return 1
    print("Release evidence gate passed for the exact candidate commit.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
