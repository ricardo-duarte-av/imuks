# imuks: a native iOS client for gomuks

Instructions for the Claude session that starts this project. They were written on 2026-12-24, after reading
the source of xmuks, gomuks and gomuks-push. Read all of it before writing code.

## Context

imuks is the iOS sibling of [xmuks](https://github.com/ricardo-duarte-av/xmuks), a native Android client for
[gomuks](https://github.com/gomuks/gomuks). gomuks runs on a server and does the Matrix work: sync, encryption
and push. The client is a fast native front end for it. imuks should use iOS's Liquid Glass design fully.

The owner's constraints:

- They have no iPhone, no Mac and no Apple Developer account. They work from Linux.
- Someone they know can test on a real iPhone.
- They will pay Apple's $99/year only if the app proves itself.

**Verdict:** feasible, and worth a cheap prototype. Writing the code is the smaller problem. The larger one is
that the owner can't see or feel the result, so the tester sets the pace.

**Scope, as decided on 2026-12-24:** carry on past the prototype to xmuks parity, without waiting for a go/no-go.
The checkpoint only decides whether to pay the $99. Push and other paid features wait for that.

| Milestone | Contents |
|---|---|
| M0 | Phase 0: the pipeline |
| M1 | Phase 1: the core, multi-account from the start |
| M2 | Phase 2: a daily-usable app |
| M3 | Richer messages: threads, polls, pins, media, voice, stickers, completion |
| M4 | Account switcher; room and people administration; profiles; search; preferences |
| M5 | Widgets, translation, appearance, sharing; then calls, with their own plan |

## Reference repositories

Clone these next to this repo and read them. Don't change them unless asked.

| Repo | Use it for |
|---|---|
| `ricardo-duarte-av/xmuks` | Behaviour, tests and fixtures to port |
| `ricardo-duarte-av/gomuks` | The backend: the owner's fork, with extra push behaviour |
| `ricardo-duarte-av/gomuks-push` | The push gateway (only after a "go") |

In gomuks, `pkg/gomuks/server.go` lists the HTTP routes and `pkg/hicli/jsoncmd/` defines the commands and events.

## What is easy and what is hard

| Part | Assessment |
|---|---|
| Matrix, encryption, sync | Already done by gomuks. imuks uses `/sse`, `/exec/{command}`, `/media/{server}/{media_id}`, `/upload` and `/auth`, all under `/_gomuks/`. |
| Reuse from xmuks | Design, tests and fixtures, not code. It is 77k lines, and most of it is tied to Compose, Hilt, Room or OkHttp. |
| Building without a Mac | GitHub's standard macOS runners are free for public repos. |
| Liquid Glass | Standard SwiftUI bars, tabs, sheets and search get it from the SDK. The effort is in restraint: glass on controls, never on message bubbles. |
| Timeline scrolling | The hardest UI work, and the part a simulator can't judge. |
| Push | Needs the paid account, plus changes in gomuks and gomuks-push. |

## Decisions

- **Native Swift and SwiftUI, not Kotlin Multiplatform.** Sharing code would mean replacing Hilt, OkHttp and
  zstd-jni in a working xmuks, and the UI, the largest part, still couldn't be shared.
- **iOS 26 minimum**, so there are no pre-glass fallbacks.
- **Timeline in `UICollectionView`** with SwiftUI cells. Developers report scroll jumps with `LazyVStack` on
  iOS 26, and different ones in the iOS 27 betas.
- **SQLite through GRDB as the source of truth** for rooms, state, account data and the outbox, as Room is in
  xmuks. Timelines stay in memory, also as in xmuks: saved ones would have holes after a catch-up.
- **Multi-account core from the first commit.** Each account has a random local ID and its own files, session,
  stream and outbox. Nothing in the core assumes a single account.
- **XcodeGen (`project.yml`)**, so nobody needs the Xcode app to edit the project.
- **This repo must be public.** That is what makes the macOS runners free.
- **Builds run in CI only**: the owner has no Mac.
- **Work on `main`.** Never create a branch unless the owner asks.

## Phase 0: prove the pipeline

Do this before writing any real app code.

1. Create an app target, a Swift package for the core, and one glass tab-bar screen.
2. Set up CI on `macos-26`: build, test, and upload simulator screenshots (light, dark, large text) as artifacts.
   Check which Xcode versions the image has rather than assuming one.
3. In the same workflow, package an unsigned `.ipa` as an artifact.
4. The tester signs and installs it with their own Apple ID, through SideStore or a similar tool. Check the
   tool's current instructions for their iOS version; these change often.

**Stop here if** the tester can't install it, or won't re-sign it every 7 days. Free signing requires that.

**Ask the owner now:** which backend will the tester use? gomuks serves one Matrix account per instance, so the
tester needs their own instance, or one the owner hosts for them. They must not be given the owner's real
instance.

## Phase 1: core, no UI

Port the behaviour of these xmuks files, and their tests, to Swift. Kotlin sources are under
`<module>/src/main/kotlin/pt/aguiarvieira/xmuks/`, and tests under `<module>/src/test/`.

| xmuks module and files | What to carry over |
|---|---|
| `core/protocol`: `Sync.kt`, `Events.kt`, `FrameDecoder.kt` | Models and stream decoding. Reuse the fixture `core/protocol/src/test/resources/stream.jsonl`. |
| `core/network`: `GomuksConnection.kt`, `SseClient.kt`, `ExecClient.kt`, `AuthApi.kt` | SSE only while the app is in the foreground, `last_server_ts` catch-up, and `txn_id` + `start_ts` idempotency |
| `core/database`, and `sync/SyncIngestor.kt` in `core/data` | Schema and ingest |
| `core/data`: `timeline/TimelineStore.kt`, `timeline/TimelineItemBuilder.kt` | Edits, replies, reactions |
| `core/data`: `outbox/Outbox.kt` | Durable sending that never sends a message twice |

Lessons that already cost time in xmuks:

- Negative timeline row IDs are valid: they are back-paginated history. Pagination cursors skip only 0.
- The `/sse` stream is a single compressed stream that never ends, flushed after each event. The decoder must
  emit data mid-stream; one that waits for the end of the frame shows nothing.
- Real accounts are large. One with about 650 rooms gets 1.9 MB of JSON on a full sync, or 0.38 MB with zstd.

Compression needs a spike: gomuks offers zstd or deflate on `/sse`, and its deflate is raw, without the zlib
header. `URLSession` asks for compression by default, so start by sending `Accept-Encoding: identity`, then check
whether it emits compressed data mid-stream before adding a zstd library.

## Phase 2: a prototype worth judging

- Login, with credentials in the Keychain
- Chats, DMs and Spaces tabs, with search
- Timeline: formatted text, images, replies, reactions, edits, receipts, typing
- Composer: text, reply, edit, react, send a photo
- Light and dark themes, Dynamic Type, VoiceOver labels, Reduce Transparency

**Left for later milestones:** calls, threads, polls, widgets, stickers, the account switcher, room
administration and sharing. Push needs the paid account.

**Size:** about 8,000 lines of Swift for phases 1 and 2. CI rounds, fixes and above all tester feedback will
take far longer than writing it.

## Checkpoint: go or no-go

Pay the $99 only if all of these hold:

- The tester **chooses** to open imuks over their current client while they're using the phone.
- Scrolling, the keyboard and loading history feel right on their device.
- Someone will keep testing. For long-term maintenance, the owner should buy a used iPhone (11 or newer) at this
  point; it will help more than a Mac.

Before paying, check Apple's enrolment steps for the owner's country. Identity verification is mandatory, and it
is often done in the Apple Developer app on an Apple device. Reports of doing it on the web without one are only
anecdotal.

## If it's a go (needs a separate plan)

1. **TestFlight** from CI with an App Store Connect API key. Builds last 90 days, and still no Mac is needed.
2. **Push.** This is the riskiest item:
   - `push.go` in gomuks-push: `ToFCM()` only fills in Android settings, so it needs an APNs section chosen by
     `app_id`. Firebase then relays to Apple.
   - `pkg/gomuks/push.go` in gomuks: the payload is encrypted, so the gateway can't tell a new message from a
     dismissal. iOS needs different push types for each, so gomuks must send an unencrypted hint.
   - The app needs a notification service extension to decrypt and display messages.
   - Clearing notifications read elsewhere will be less reliable than on Android. Background pushes are throttled,
     and Apple's filtering entitlement needs approval that can take months.
3. **xmuks parity**, in the order testers ask for it. Leave calls until last.

Licensing: gomuks is AGPLv3, and its `LICENSE.iOS` adds permission for App Store distribution. imuks only talks
to gomuks over HTTP, and should not copy its code without considering that licence.

## Verification

- **Every push:** unit tests ported from xmuks (decoder, ingest, outbox, timeline builder), plus UI tests against
  a fake gomuks server replaying `stream.jsonl`.
- **Look:** read the simulator screenshots from CI. The owner can also click through a simulator build in a browser
  on Appetize, whose free tier is reported as 30 minutes a month, in 3-minute sessions.
- **Live server:** ask the owner for a test instance and which rooms may be written to. Treat all other rooms as
  read-only: they contain real people.
- **Secrets:** never put credentials, server addresses or room contents in this public repo, its CI logs or its
  screenshots.
- **Real device:** a short checklist per build for the tester: install, log in, fast scroll, load history,
  keyboard, airplane mode then send, reopen after an hour.

## Facts to recheck

These came from web searches in December 2026, and change often:

- [macOS 26 runners](https://github.blog/changelog/2026-02-26-macos-26-is-now-generally-available-for-github-hosted-runners/)
  and [Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)
- [Free and paid Apple memberships](https://developer.apple.com/support/compare-memberships) and
  [capabilities by membership](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)
- [Identity verification](https://developer.apple.com/help/account/membership/identity-verification/)
- [TestFlight limits](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/)
- SwiftUI scrolling reports for [iOS 26](https://developer.apple.com/forums/thread/805306) and
  [iOS 27](https://developer.apple.com/forums/thread/848608)
- [Delays in notification filtering approval](https://developer.apple.com/forums/thread/860032)
- [Appetize free tier](https://agentdeals.dev/vendor/appetize)
