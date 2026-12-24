# Next steps

Where imuks stands on 2026-12-24, and what's missing compared with [xmuks](https://github.com/ricardo-duarte-av/xmuks).
The reasons behind the design are in [ios-instructions.md](ios-instructions.md).

| Milestone | State |
|---|---|
| M0 Pipeline | Done |
| M1 Core | Done |
| M2 Daily-usable app | Written; never tried on a real iPhone |
| M3 Richer messages | Not started |
| M4 Accounts, rooms and people | Not started; the core already handles several accounts |
| M5 Remaining parity | Not started |

## Do first

1. **Start from build 15.** Every test passes on it, and its screenshots look right in light, dark and large text.
2. **Get it to the tester.** They need their own gomuks over HTTPS, hosted by the owner. The build and what to try are
   in the [release](https://github.com/ricardo-duarte-av/imuks/releases/tag/build-15). Skip builds 10, 12 and 13.
3. **Settle scrolling, the keyboard and history on a real phone before M3**, which builds on the same timeline.
   A simulator can't judge these. Most in doubt: dragging the keyboard down (does the message box follow?), fast
   scrolling through long history, and swiping left to reply.

## Loose ends in what exists

- Small: the gap between the red mark and "Not sent" under a failed message is too wide.
- UI tests take about 7 minutes a run. Splitting them into classes would let them run in parallel.
- Not tried by hand or by a test: Reduce Transparency, VoiceOver, landscape and iPad.
- Not tried from the app itself: a real gomuks. The core is, by `LiveSendingTests` (needs the login in the environment;
  sends only in `TEST` rooms).
- Jumping to a message loads at most six pages of history, then gives up. xmuks shows a window around it
  (`get_event_context`).
- Links to people and rooms do nothing yet.
- A room's members are fetched only as they turn up in the timeline.
- No setting for sending read receipts or typing: both are always on.

## Missing compared with xmuks

### M3: richer messages

**Reading**
- [ ] Threads: a thread's own screen, and the summary under its first message (now only a label and a count)
- [ ] Polls: showing, voting, creating, ending (now shown as text)
- [ ] Pinned messages: the bar, the list, pinning
- [ ] Link previews: showing them (the core already reads them) and adding them while writing
- [ ] Playing videos, sounds and voice messages in place; moving GIFs (now a card, or a still picture)
- [ ] Opening, saving and sharing files; PDF preview
- [ ] Locations on a map (now a card)
- [ ] Galleries as a grid, and swiping between a room's pictures
- [ ] A message's edit history, its source, and who reacted with what
- [ ] Deliberate look at a deleted message's content, where gomuks still has it
- [ ] Maths, and colours in code blocks
- [ ] Bot buttons under messages (MSC4604)
- [ ] Bridges: network logos and delivery ticks

**Writing**
- [ ] Suggestions while typing: `@` people, `#` rooms, `:` emoji
- [ ] `@room`, with a check that we're allowed to
- [ ] gomuks and bot `/commands`, with a form for their parameters (now refused, except those that only format text)
- [ ] Custom emoji and sticker packs; recent emoji; skin tones; flags
- [ ] Taking a photo or video in the app; sending videos and files; pasting pictures
- [ ] Several pictures as one gallery message; spoilers; sending the original size
- [ ] Recording voice messages. **Check early** that iOS can record and play the Ogg Opus that Matrix uses
- [ ] Sending a location
- [ ] Choosing a per-message profile (MSC4144)
- [ ] Forwarding

### M4: accounts, rooms and people

- [ ] Adding and switching accounts (now one is shown at a time, and only by logging in)
- [ ] Hold a room in the list: favourite, low priority, mute, mark read, leave
- [ ] Invites: accepting, declining, sending
- [ ] Room directory, previews, joining by address, creating rooms and DMs
- [ ] Room info: name, topic, picture, access, history visibility, encryption, raw state, media gallery
- [ ] Members, moderation and power levels
- [ ] Profiles, with pronouns, status, banner and biography; mutual rooms; ignoring; editing your own
- [ ] Private names, pictures and notes for people (MSC4529, MSC4441)
- [ ] Spaces: reordering, adding and removing rooms, rooms not joined yet
- [ ] Searching messages (gomuks' index and the server's); past mentions
- [ ] gomuks' preferences, and notification rules per room and by keyword

### M5: the rest

- [ ] Room widgets
- [ ] Translating messages on the device (Apple's Translation framework)
- [ ] Appearance options, and room colours
- [ ] Sharing messages and media out of the app
- [ ] Sharing into imuks: needs an extension with shared storage; see whether free signing allows it
- [ ] iOS extras in place of Android's: Home Screen quick actions, Siri and Shortcuts
- [ ] Voice and video calls with Element Call (LiveKit's Swift SDK): last, and with a plan of their own

### Waiting for Apple's $99 a year

- [ ] Notifications, with inline reply. Also needs changes in gomuks and gomuks-push, and a notification extension
- [ ] CarPlay and Apple Watch, which build on notifications
- [ ] TestFlight, instead of re-signing every 7 days

Not planned, being Android's own: Material styling and dynamic colour, Direct Share, Wear OS and Android Auto as such.

## Worth knowing when picking this up

- The app only builds in CI. A run on the Avrea Macs costs about $0.47, so push in batches. Deleting the repository
  variable `MACOS_RUNNER` goes back to GitHub's free, slower Macs. Changes to `.md` files alone don't start a run.
- Look at the `screenshots` artifact after every run. A room hidden behind a blur once passed every test but one
  unrelated to it.
- When a UI test fails, the step "Say what failed, and where" gives its line.
- The message list is a `UITableView` turned upside down. The system's scroll edge effect gets confused by that and
  is off; `EdgeFade` in `RoomView.swift` stands in for it. It must stay a plain fade: no blur, no material.
- After changing any text in the UI, run `scripts/update-strings.py`.
