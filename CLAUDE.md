# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

```sh
swift build                      # debug
swift test                       # 380 tests, swift-testing (not XCTest)
swift test --filter <name>       # one test or one suite, by name
./build.sh                       # release, packages SquadsMac.app, draws the icon
```

`build.sh` embeds the CLI in the bundle, so the app cannot fall back to an
older one at runtime. It takes `$SQUADS_CLI_BIN`, or `~/.local/bin/squads-cli`,
and refuses to package a build without the `watch --events`,
`--include-self` and `--report-activity` flags the app depends on, without
`chats reply --image` or `chats edit --remove-images`, or one
older than squads-cli 0.9.0, which places images in the text and sends files
over 4 MB. 0.8.0 added `chats edit`. 0.7.15 is where
`chats download-file` redeems a share link you have never opened. 0.7.14 is where the watch stream stopped dropping pictures
and files sent with no text, and gained `files` and `deleted`. 0.7.13 is where
`mail list --focus` splits the inbox into Focused and Other. 0.7.11 reconnects a push socket that died while
the Mac slept instead of waiting minutes for the kernel to drop it. 0.7.10 is
where `teams channels` with no team lists every channel the Channels tab
shows. 0.7.8 is where the `typing` event gained
`from_mri`, so your own typing on another device is left out. 0.7.1 is where `chats reply`
stopped answering 404 for every chat. 0.7.0 is where
`chats receipts` reports how far someone else has read and the `read` event
carries `read_upto`. 0.6.0 is where `auth login --format json`
prints the device code the sign-in screen reads, and where the watch stream
gained the `unread` event and `content_html`. To package a branch build instead:

```sh
SQUADS_CLI_BIN=/path/to/squads-cli/target/release/squads-cli ./build.sh
```

Env vars the app reads: `SQUADS_CLI_BIN` (which CLI to use),
`SQUADS_MAC_TIMING` (stopwatch, body counts and a display-link frame meter, all
written to stderr), `SQUADS_MAC_RESIZE_DRILL` (a chat id: the window opens
it, then resizes itself through a faked live resize and logs where the list
stands on every frame), `SQUADS_MAC_CHAT` (a chat id: the window opens it)
and `SQUADS_MAC_MAIL` (`1`: the window opens the mail and the newest message
already read; any other value: the first read one whose subject contains it).
The drills never touch the pointer, so capture them with
`screencapture -l <window id>` rather than by dragging the corner.
`Tools/demo.sh` runs the app on the invented data of `Tools/demo/squads-cli`
and saves the README screenshots.

## What this is

A window over [`squads-cli`](https://github.com/aymericcousaert/squads-cli). The
app makes no network calls of its own. Every request is a CLI process, and the
CLI owns auth, the Teams API and the Trouter push socket.

Two kinds of process, in `CLI.swift` and `Stream.swift`:

- **One long-lived `watch --push --json --events all --include-self`**, supervised
  by `Stream`, which restarts it with a backoff and republishes each decoded line
  on a `PassthroughSubject`. A subject, not `@Published`: two events in one tick
  must both arrive, not coalesce.
- **Short one-shot commands** for everything else. `CLI.run` never blocks a
  thread — a wait would hold one of the cooperative pool's few threads while the
  work that ends the wait needs one too.

`Session` owns `Chats`, `Conversation` and `Stream` and routes events between
them. `ROADMAP.md` lists which CLI commands the app does not call yet.

## Things that will bite you

**The message list is an AppKit scroll view the app owns.** `ChatScroll` hosts
one SwiftUI `MessageColumn` with every row laid out — a chat is sixty messages
plus what arrives, so nothing is estimated. The column reports its height at
the current width, and `ChatScroll` sets the document to it and holds the end
in the same pass, before anything is drawn; it also holds it in `tile()` when
the window or the composer changes size. Only the reader's own scroll unpins
it. Do not go back to a lazy SwiftUI list steered from outside: it drew blank,
answered a frame late and threw the reader to the top on a short estimate. The
cost is resizing, which lays every row out again: about 250 slow frames over
the resize drill against 107 for the lazy list, and 0 against 2 to 3 while
scrolling.

**Per-frame state changes are expensive.** Any state change dirties the view
graph, and AppKit answers by asking SwiftUI for the window's minimum content
size, which lays out the whole list. Hover fired on every row sliding under the
pointer and dropped 40% of frames; it is now gated on a settled list. Text
becomes selectable on first hover rather than always, because selectable text
costs a focus responder per line and SwiftUI walks all of them on every redraw.
Measure with the frame meter before and after, not with profiler sample shares.

**Selectable text is a hosted AppKit view, and it asks for a layout.** Each
run of selectable text gets one, and every SwiftUI update of it sets a font,
which invalidates its intrinsic content size, which asks for another update. A
few of those settle. Ninety-seven — one per row scrolled past, which is what
latching selection on hover and never letting go leaves behind — never do: the
main thread spins at 100% and the window stops answering. It is a freeze, not a
crash, so nothing is written to `~/Library/Logs/DiagnosticReports`; `sample` on
the live process is how it was read. `SelectionLatch` keeps the last three rows
pointed at, and takes it back from the rest.

**A pushed message is timed by its id.** Teams message ids are the compose time
in epoch milliseconds (`Timestamp.inMessageID`). The `time` field on a watch line
is when the CLI printed it, so trusting it stamps a replayed backlog with now.

**Signing in is a CLI process the window drives.** `SignIn` runs
`auth login --format json`, which prints the device code and then the line
saying the token is stored. An expired refresh token does not say
"Not authenticated" — it says `invalid_grant` from Microsoft — and
`CLI.saysSignedOut` has to know both or the window paints a 400 body at you.

**A pass-through overlay cannot change the cursor.** AppKit delivers a cursor
update by hit testing, so a view that returns nil from `hitTest` is never asked,
and one that does not take the clicks and the selection with it. `LinkCursor`
therefore measures rather than intercepts: it lays the runs out again with
TextKit — which agrees with SwiftUI to the pixel — and compares the pointer
against the rectangles in `onContinuousHover`. It changes no SwiftUI state on a
mouse move, because that would lay out the whole message list for every one.

**Whoever sets the cursor last wins, and selectable text sets an I-beam.** Both
run off the same mouse event, so asking once left the hand showing about one
time in three. `LinkCursor` asks again on the next turn of the run loop, which
is also what beats the arrow from the line the pointer has just left.

**The socket announces a backlog every time it connects.** Three
`message_loss` lines land within a second of the watch starting, and answering
them with a resync ran a second `chats list` over the one the launch had
already started — the window said "resync" for as long as that took, over
nothing. `Session` ignores a loss until the launch fetch has landed.

**A reply is an ordinary message.** There is no reply endpoint for a chat —
Graph has one for a channel, and pointing it at a chat answers 404. What makes
a message a reply is its HTML opening with a `schema.skype.com/Reply`
blockquote naming the message answered. The CLI builds that; the window only
picks the target and hands it over.

**An edit replaces the whole text, so the box has to hold all of it.** The CLI
keeps the reply quote and the files. It keeps the pictures too, but beside the
text, so the box holds each one where it stands, and `--remove-images` says one
was taken out. `RichText` reads the rest into the box and writes it back; what
the box cannot edit, a table say, is one character carrying its own HTML. A
mention is stored without its `@`, which is put back, because the CLI only keeps
a mention it finds as `@Name`. A tag `RichReader` does not know is lost on the
first edit.

**An image is one character of the text, and a file is not in it.** The image is
a U+FFFC carrying a `richPicture`, on a line of its own, and its HTML is `<img
src="cid:…">`: `OutgoingPicture.numbered` turns that into the `cid:1` the CLI
swaps for the uploaded one. Other files, a PSD, a TIFF or a GIF over the limit
among them, wait in `Conversation.attached` and go with `--attachment`; `chats
reply` takes none, so they follow a reply in a message of their own. An image or
a file alone has no words to match its copy on screen by, so `settled` counts
them. `OutgoingPicture.pack` leaves the bytes alone when it can: Graph takes 4
MB a picture, and a photo loses its location on the way out. The box reads no
image type itself, so `RichTextView` answers ⌘V and Edit > Paste for them.

**The message box says what text is, not how it looks.** Every character carries
a `RichFormat` and a `RichBlock`, and `RichStyle` works out the fonts from them.
List markers are drawn in `drawBackground`, never typed. The empty last line has
no character to carry a block, so `RichTextView.tail` holds it. Loading a
message empties the undo stack: its steps belong to text that is gone.

**What you type has to sit where it will once sent.** A row is SwiftUI and the
box is TextKit, so both take their gaps and padding from `BlockMetrics`: change
a number there, never in one of them. `RichLayout` adds the padding to the line
fragments, because AppKit drops paragraph spacing above a first line. It depends
on the neighbouring lines, so every change lays the whole box out again.

**A read receipt needs both sources, and neither covers the other.** The push
socket reports someone's read marker only when they move it, which says nothing
about what happened before the window opened; and no list endpoint carries
another member's marker — not the chat list, not the thread's own member list.
`chats receipts` reads `GET /threads/{id}/consumptionhorizons`, which has them
all, and `Conversation` takes the later of that and the live `read` event.
Direct chats only: in a group, one member being ahead is not "read".

**Nobody sees you unless the watch counts as a client.** Teams reads your
availability off the clients connected for you. A state stated outright, the
way the Teams menu does it (`users presence --set`), only shows while at least
one of them is connected: with none, you are Offline whatever you stated. The
watch runs with `--report-activity`, which declares the push socket as a client
and sends the `user.activity` event the web client sends, so the dot follows the
socket and goes when it does. `MyPresence` still claims Available once the
session is up and hands it back on quit and before the Mac sleeps; a force quit
leaves that claim behind. `--set offline` is refused by the CLI because the
service reads Offline as a reset.

**Other people's presence is fetched once, then streamed.** The CLI subscribes
when the watch starts and Teams replies with the state of all 100 subscribed
people in the same millisecond, so the stream is both the snapshot and the
updates. Its socket takes 3 to 9 seconds to connect, though, so the launch also
runs one `users presence --users` over everyone in the chat list, which answers
95 people in about 1.7 seconds. It prints a label ("🔴 Do Not Disturb"), not
the wire value, and it never overwrites a dot the stream has already set. The
burst is why `Presences` keeps an object per person, the way `Avatars` does —
one published dictionary would redraw every row in the list a hundred times in
one tick.

**Only one event on the stream speaks for you.** `unread` carries your own read
marker, from the frame Teams sends about the conversation. A `read` event is a
colleague moving theirs, and acting on one would wipe a group chat's badge the
moment anyone looked. `Chats.apply` keeps them apart.

**Three sources disagree about unread.** The service only counts what its own
clients have seen, the disk cache cannot know anything current, and the chat on
screen is ahead of the receipt just sent. `Chats.reconciled` is where that is
settled; read its comment before touching it. It keeps a badge only while the
fetch that would clear it was already in flight — anything older defers to the
service, which is what lets a chat read on your phone stop being unread here.

**A live message is drawn from its HTML, not its text.** The stream carries both:
`content` is flattened for a terminal, and flattening runs a quoted reply's
author into the line below it. `Conversation.blocks(of:)` prefers `content_html`
so a pushed message renders exactly like a fetched one.

**The app delegate never hears about launching.** SwiftUI installs its own
`NSApplicationDelegate` and forwards to the one `@NSApplicationDelegateAdaptor`
names, and it does that after `applicationDidFinishLaunching` has been posted,
so that method is simply never called. `applicationWillTerminate` is, which is
why the watch child does die. Anything that has to exist before the first event
has to be made by whatever needs it: the banner panel is a `lazy var` on
`Notifier`, built by the first message that earns one.

**A banner is a panel of our own, not a system notification.** macOS decides
which display one of those lands on, and this one has to stay off a screen being
shared. `BannerWindow` is a borderless `.nonactivatingPanel` at `.statusBar`
level that joins every space, so it floats over a fullscreen call. Its height is
computed from the number of cards rather than measured, because the panel has to
be the right size before SwiftUI draws into it. The blur behind a card is an
`NSVisualEffectView`, which does not follow a SwiftUI frame that is moving — a
card that slides in arrives as words with no card under them — so cards fade.

**Caches are real files in `~/Library/Caches`** — `squads-mac-chats.json` and
`squads-mac-avatars/`. Never run the app against a fake CLI with the real home.
Setting `HOME` is not enough: Foundation finds the caches through
`CFFIXED_USER_HOME`, so set both, as `Tools/demo.sh` does.
Otherwise a failed photo fetch is written down as a permanent "this person has no photo",
and fake chats paint on the next launch.

**Mail is polled, and its HTML is the sender's.** The watch socket carries
Teams only, so `Mailbox` reads `mail list` again every minute while the mail
is on screen; the list carries whole bodies, so opening a message runs no
command. The body is shown in a `WKWebView` with no script, a non-persistent
store and a content rule blocking every http(s) load until "Show images": a
remote image is how a sender learns you opened the mail. Only the page's own
`about:blank` load is allowed; a clicked link opens in the browser.

## Conventions

- Comments explain why, not what. Three lines maximum. Simple English, British
  spelling. Match the density of the file you are in.
- Fixtures in `Tests/SquadsMacTests/Fixtures` are invented, not captured. Keep
  them structurally valid — real id shapes, and a message id whose epoch
  milliseconds match its own `composeTime` — and keep them obviously fake.
- Anything measured belongs in the commit message with its number.
