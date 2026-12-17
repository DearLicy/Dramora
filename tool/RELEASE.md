# Dramora release checklist

A normal push validates the code and updates GitHub Pages. A pull request
validates and builds web without deploying. Neither publishes a GitHub Release.

1. Update `version` in `pubspec.yaml` (including a monotonically increasing
   build number) and update `release-notes.md`. Commit to `main`.
2. Run **Build Dramora** on `main` with `build_mobile` on and
   `publish_release` off. Use the resulting Android APK, unsigned iOS IPA
   (sign it for test installation), and matching web build for verification.
3. Have at least two independent delegated reviewers test that exact SHA
   against the full app feature inventory. Test on the applicable platforms
   and record device/OS/build, steps and results. Compute SHA256 of both
   original artifacts before any iOS test signing; include both in the report. Record all sub-features in
   the linked reports; a broad app launch check is not enough. Missing,
   skipped, failed, or unverified functionality blocks publication.
4. The repository owner records the review in a repository issue and closes
   it only after checking the linked reports. Use the format below. Do not
   publish private information, credentials, or confidential logs.
5. Run **Build Dramora** on `main` with `publish_release` on, the tested
   full `verified_sha`, the tested `candidate_run` ID, and the closed
   `evidence_issue` number. If `main` changed, repeat verification for the
   new candidate. The workflow checks the live `main` head at the evidence gate
   and again immediately before publishing. It rechecks CI and promotes the original tested APK
   and IPA from that successful candidate run without rebuilding or resigning
   them. Missing, expired, or checksum-mismatched artifacts fail publication. An existing tag
   or release is never overwritten.

The workflow checks the structure and provenance of the attestation, not
whether a human or agent actually exercised each feature. The reviewers and
owner must check the underlying evidence before dispatching.

```markdown
Full SHA: `<40 lowercase hexadecimal characters>`
Candidate run: `<GitHub Actions candidate run ID>`
APK SHA256: `<64 lowercase hexadecimal characters>`
IPA SHA256: `<64 lowercase hexadecimal characters>`
- [x] startup-navigation-accessibility: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] home-discovery-search: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] details-episodes-and-playback: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] auth-profile-and-interactions: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] history-favorites-and-settings: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] downloads-offline-and-background: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] updates-deep-links-and-announcements: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] web-preview: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] android-signed-install-upgrade: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] ios-install-and-smoke: reviewer=<agent>; evidence=<PASS notes and https://...>
- [x] full-feature-inventory: reviewer=<agent>; evidence=<PASS notes and https://...>
```
