import unittest

from tool.release_evidence import CHECKS, verify, verify_candidate, verify_live_main


SHA = "a" * 40
OTHER = "b" * 40
RUN = "12345"


def issue():
    rows = [
        f"- [x] {check}: reviewer=agent-{index % 2}; "
        "evidence=PASS on candidate platform (https://github.com/example/evidence)"
        for index, check in enumerate(CHECKS)
    ]
    return {
        "state": "closed",
        "author_association": "OWNER",
        "user": {"login": "owner"},
        "closed_by": {"login": "owner"},
        "body": "\n".join([
            f"Full SHA: `{SHA}`",
            f"Candidate run: `{RUN}`",
            f"APK SHA256: `{'a' * 64}`",
            f"IPA SHA256: `{'b' * 64}`",
            *rows,
        ]),
    }


class ReleaseEvidenceTest(unittest.TestCase):
    def test_accepts_a_complete_exact_report(self):
        verify(issue(), SHA, RUN)

    def test_rejects_an_open_issue_or_outside_author(self):
        for override in (
            {"state": "open"},
            {"author_association": "NONE"},
            {"author_association": "COLLABORATOR"},
            {"closed_by": {"login": "someone-else"}},
            {"pull_request": {}},
        ):
            with self.subTest(override=override), self.assertRaises(ValueError):
                verify(dict(issue(), **override), SHA, RUN)

    def test_rejects_wrong_sha(self):
        with self.assertRaisesRegex(ValueError, "exact commit"):
            verify(issue(), OTHER, RUN)

    def test_rejects_failed_or_skipped_area(self):
        for marker in ("[ ]", "skipped", "failed", "unverified"):
            fixture = issue()
            stem = f"- [x] {CHECKS[0]}: reviewer=agent-0; evidence=PASS"
            changed = stem.replace("[x]", marker) if marker == "[ ]" else (
                stem.replace("PASS", marker)
            )
            fixture["body"] = fixture["body"].replace(stem, changed)
            with self.subTest(marker=marker), self.assertRaises(ValueError):
                verify(fixture, SHA, RUN)

    def test_rejects_missing_link_or_duplicate_area(self):
        fixture = issue()
        row = fixture["body"].splitlines()[-1]
        for body in (
            fixture["body"].replace("(https://github.com/example/evidence)", "", 1),
            fixture["body"] + "\n" + row,
        ):
            with self.subTest(body=body), self.assertRaises(ValueError):
                verify(dict(fixture, body=body), SHA, RUN)

    def test_rejects_same_reviewer_for_every_area(self):
        fixture = issue()
        fixture["body"] = fixture["body"].replace("agent-1", "agent-0")
        with self.assertRaisesRegex(ValueError, "two independent reviewers"):
            verify(fixture, SHA, RUN)

    def test_rejects_evidence_for_a_different_candidate_run(self):
        with self.assertRaisesRegex(ValueError, "artifact run"):
            verify(issue(), SHA, "23456")

    def test_candidate_requires_matching_sha_and_all_platform_jobs(self):
        repo = "DearLicy/Dramora"
        run = {
            "head_sha": SHA,
            "head_branch": "main",
            "event": "workflow_dispatch",
            "conclusion": "success",
            "path": ".github/workflows/build.yaml",
            "repository": {"full_name": repo},
            "head_repository": {"full_name": repo},
        }
        jobs = {"jobs": [
            {"name": name, "conclusion": "success"}
            for name in ("validate", "build-web", "build-android", "build-ios")
        ]}
        verify_candidate(run, jobs, SHA, repo)
        with self.assertRaisesRegex(ValueError, "exact SHA"):
            verify_candidate(run, jobs, OTHER, repo)
        jobs["jobs"][-1]["conclusion"] = "skipped"
        with self.assertRaisesRegex(ValueError, "build-ios"):
            verify_candidate(run, jobs, SHA, repo)

    def test_rejects_unrecorded_package_checksum(self):
        fixture = issue()
        fixture["body"] = fixture["body"].replace("APK SHA256:", "Missing:")
        with self.assertRaisesRegex(ValueError, "SHA256"):
            verify(fixture, SHA, RUN)

    def test_live_main_accepts_the_exact_reviewed_sha(self):
        verify_live_main(f"{SHA}\trefs/heads/main\n", SHA)

    def test_live_main_rejects_advance_missing_or_wrong_ref(self):
        for live in (
            f"{OTHER}\trefs/heads/main\n",
            f"{SHA}\trefs/tags/v1.2.3\n",
            "",
            f"{SHA}\trefs/heads/main\n{OTHER}\trefs/heads/main\n",
        ):
            with self.subTest(live=live), self.assertRaisesRegex(ValueError, "Remote main"):
                verify_live_main(live, SHA)
