# imuks — notes for Claude

- Work on `main`. Never create a git branch unless explicitly asked to.
- The app only builds in GitHub CI (`.github/workflows/ci.yml`): there's no Mac here. After a push, check the run
  and look at the `screenshots` artifact, not just whether it passed.
- Every build becomes a GitHub pre-release whose text starts with `RELEASE_NOTES.md`: keep it true for the tester
  (what works, what doesn't yet, what to try) in the same push as the change.
- `scripts/test-core.sh` runs the core's tests locally in Docker. Run it before pushing a change to
  `Packages/ImuksCore`, which must keep building on Linux (no UIKit, SwiftUI or Apple-only APIs without `#if`).
- This repo is public. Never commit credentials, server addresses, or anything captured from a real account, and
  keep them out of CI logs and screenshots.
- On a live server, send only in rooms whose name starts with `TEST`. Other rooms hold real people.
- `../xmuks` (behaviour and tests to port), `../gomuks` (the backend) and `../gomuks-push` are read-only references.
  Don't copy gomuks code: it's AGPL.
- The core is multi-account: nothing in it may assume a single or "current" account.
- Never hard-code the bundle ID, a Keychain group or an App Group: sideloading tools rewrite them.
- UI strings go in `Packages/ImuksUI/Sources/ImuksUI/Resources/Localizable.xcstrings`.
- Liquid Glass is for controls and bars only, never message bubbles or list rows.
