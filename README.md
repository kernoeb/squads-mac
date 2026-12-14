# SquadsMac

A native macOS window for Microsoft Teams and Outlook, built on
[`squads-cli`](https://github.com/aymericcousaert/squads-cli). The app makes no
network calls of its own: every request is a `squads-cli` process.

SquadsMac is an unofficial project. It is not made, endorsed or supported by
Microsoft. Teams and Outlook are trademarks of Microsoft.

## What it does

- **Teams chats**: read, send, reply, react, download files and images. New
  messages arrive live on the CLI's push stream, with banners and a dock badge.
- **Teams channels**: read the channels of every team you belong to.
- **Calendar**: one week at a time, with a banner 5 minutes before a meeting.
- **Mail**: read Outlook mail, read only, with the inbox split into Focused and
  Other. Remote images stay blocked until you ask for them.
- **Presence**: shows who is available, and shows you as available while the
  window is open.

## Requirements

- macOS 14 or later
- Swift 6 (Xcode 16 or the matching command line tools)
- [`squads-cli`](https://github.com/aymericcousaert/squads-cli) 0.7.13 or later,
  installed at `~/.local/bin/squads-cli` or named by `$SQUADS_CLI_BIN`

## Build and run

```
./build.sh
open SquadsMac.app
```

`build.sh` builds a release, draws the icon and copies `squads-cli` into the
bundle. For development:

```
swift build
swift test
```

On first launch the window shows a sign-in screen. It runs
`squads-cli auth login` and shows you the device code to enter in your browser.

Closing the window quits the app, which is also what stops the `watch` child.

The bundle has an ad-hoc signature only: it runs on the Mac that built it, and
another Mac refuses it. It also embeds `squads-cli`, which is GPL-3.0, so if you
share a built `.app`, share the CLI's source and licence with it.

## Licence

MIT, see [LICENSE](LICENSE). `squads-cli` is a separate project under GPL-3.0.

## Pointing it at a CLI

The app looks for `squads-cli` in this order:

1. `$SQUADS_CLI_BIN`
2. `squads-cli` inside the app bundle's `Contents/Resources`
3. `~/.local/bin/squads-cli`

`build.sh` embeds whatever `$SQUADS_CLI_BIN` points at, falling back to
`~/.local/bin/squads-cli`. It refuses to embed a build older than 0.7.13 or
without the `watch` flags the app depends on. To run a branch build straight
from the source tree:

```
SQUADS_CLI_BIN=/path/to/squads-cli/target/release/squads-cli \
  swift run SquadsMac
```

If no binary is found the window says so. It never hangs waiting for one.

## How it talks to the CLI

One long-lived process and a handful of short ones.

| | |
| --- | --- |
| Live events | `watch --push --json --events all --include-self`, one process for the session |
| Chat list | `chats list --format json`, at launch and on ⌘R |
| A conversation | `chats messages <id> --format json --limit 60`, when you open a chat |
| Sending | `chats send <id> --stdin --html`, once per message |
| An inline image | `chats download-image <url> --output <file>`, once per picture |
| An attachment | `chats download-file <chat> <file> --output <path>`, when you click one |
| Reacting | `chats react <chat> <key> --message-id <id>`, with `--remove` to take one back |
| Reactions read back | `chats reactions <chat> --message-id <id>`, after an update on that message |
| The emoji catalogue | `emoji list --format json`, once, then from a file for a month |
| A custom emote image | `emoji image <object-id> --output <file>`, once per emote |
| You | `users me --format json`, once at launch |
| Signing in | `auth login --format json`, from the sign-in screen |
| Channels | `teams channels --format json`, ahead of the Channels tab |
| Calendar | `calendar list --start <day> --end <day>`, for the week shown and every 10 minutes for reminders |
| Mail | `mail folders`, then `mail list --focus focused\|other` every minute; `mail mark --read` when you open one |

`--include-self` puts your own messages on the stream, so one sent from your
phone moves its chat up the list here too. The copy you typed in this window is
then retired by the echo instead of sitting beside it.

`Stream` supervises the watch process. The CLI reconnects its own websocket,
but nothing restarts the process, so the app does: on exit it starts another,
waiting 1, 2, 4, 8, 16 then 30 seconds when the restarts come straight back.
A session that ran for 20 seconds counts as a working connection and resets the
wait. A `message_loss` event means the socket dropped notifications, so the
window offers to refetch.

The chat list and `users me` run at the same time, and the watch process starts
beside them, so the window has its chrome and a loading list from the first
frame. `SQUADS_MAC_TIMING=1` prints how long each step took.

Two details the CLI's output forces:

- tracing warnings land on **stdout**, above the JSON, so every response is read
  from the first line that opens an array or an object
- every command fails the same way without a token, so a failed `chats list`
  answers the sign-in question too, and there is no separate `auth status` call

## The chat list

`chats list` takes about 4.3 seconds, all of it the CLI and the network, so the
window paints the list the last run left behind and corrects it when the fetch
lands. The file is `squads-mac-chats.json` in the cache directory, beside the
avatars and kept for the same week. A genuinely first run still gets the
skeleton.

It holds what a snapshot stays right about: which chats you have, what they are
called, and who is in them — enough to draw the rows and their faces. It has no
field for unread, because unread is a claim about this minute. A chat read on
your phone would light up here for nothing, and one that arrived overnight would
not. So a restored row is drawn read, and the badges appear with the fetch.

What the window learns for itself in between is not a snapshot: a message on the
push stream marks its chat unread, and that survives the fetch as it always did.

## Opening a chat

`chats messages` takes about 1.5 seconds, all of it the CLI and the network, so
the window never waits on it before drawing something.

- the message area gets a skeleton in the same frame you click, the one the
  chat list already uses while it loads
- a chat you have read is held in memory and painted at once, then refreshed in
  the background; twelve chats are kept, and the least recently read is dropped
- the first three chats in the list are read in parallel once the list is on
  screen, at background priority, so the first open is as quick as a second one
- a chat's inline images are fetched three at a time, in the order they appear;
  each one is a process, so a chat full of screenshots is a queue, not a storm

A refresh merges rather than replaces: a message the push stream delivered while
the fetch was in flight is kept, and matched on its id so it never lands twice.

No CLI call waits on a thread. Each one reads its pipes as the child fills them
and suspends until the child is gone, so however many run at once, none of them
holds a thread another needs.

`SQUADS_MAC_TIMING=1` prints what each open cost.

## Reactions

A reaction key is either a built-in emoji name, such as `like`, or one of your
tenant's own emotes, which is `<name>;<object id>`. The semicolon is the whole
of the difference: a tenant may call its own emote `heart`, so the name proves
nothing. A built-in draws as a character, out of the catalogue `emoji list`
gives; an emote draws as its image, fetched and cached the way a face is —
three at a time, "there is none" written down as firmly as the bytes.

A reaction arrives live as a `message_update`, which says which message changed
but not how. The app reads that one message's reactions back rather than the
whole conversation, two reads at a time, one in flight per message. The same
event carries the message's own text, so the words are compared before anything
is called edited.

Clicking a chip adds your reaction or takes it back, and the chip moves before
Teams is told. A failed write puts the chip back rather than leaving one Teams
never took.

The picker offers Teams' own six emoji, then the custom emotes this account has
been seen using. Teams serves no list of a tenant's emotes, so that is where
they come from: keys that have turned up on messages the app has read, kept on
disk between sessions.

## Signing in

The sign-in screen runs `squads-cli auth login --format json`, which prints a
device code. You enter it at Microsoft's sign-in page in your browser, and the
window carries on once the CLI says the token is stored.

## Sending

Return sends, Shift-Return makes a new line, and a draft stays with the chat it
was typed in. The body goes to the CLI on stdin, so nothing has to be quoted.

It is sent with `--html`, not `--markdown`. Markdown would rewrite what you
typed — `*`, `#`, `1.` all mean something — and it still collapses single line
breaks, so a Shift-Return would arrive as a space. The app escapes the text
itself and joins the lines with `<br />`.

A message appears the moment you press Return, before the network answers. The
watch stream sends your own messages back, so the real one arrives as an echo,
or with the refetch that follows the send. The local copy is then matched to it
on its text, and drops. A send that fails
leaves the message on screen, outlined in red, with the reason and a button to
try again.

## HTML

Teams sends HTML in `chats messages`, not Markdown. `HTMLText` renders it
directly rather than through `NSAttributedString(html:)`, which starts WebKit
per message and returns fonts the app did not choose.

It covers `<p>`, `<br>`, `<div>`, `<b>`/`<strong>`, `<i>`/`<em>`, `<code>`,
`<a>`, `<ul>`/`<ol>`/`<li>`, `<blockquote>` (reply and forward quotes, with the
author lifted out of the reply) and `<img>`. Named and numeric entities decode;
`&nbsp;` becomes a plain space, which is what removes the spacer paragraphs
Teams pads messages with.

It drops: tables, headings beyond a paragraph break, `style` attributes,
`@mentions` (the name shows, unstyled), and colour. An `<img>` shows its `alt`
when Teams marks it as an emoji — the character is in the `alt` — and otherwise
is fetched with `chats download-image` and drawn in the message.

## Known gaps

- **Your own message has no id until it is refetched.** `chats send` prints a
  success line, not the id it was given, so the copy on screen is matched to the
  real message on its text.
- **The picker only knows emotes it has seen.** Teams serves no list of a
  tenant's custom emotes, so the picker offers the ones that have turned up on
  messages this account has read. One nobody has used yet cannot be picked.
- **A custom emote does not animate.** Teams serves them animated; the chip
  draws the first frame.
- **Ad-hoc signature only**: fine on the Mac that built it, refused on another.
- **Mail and the calendar are read only.** To answer a mail, the reader opens it
  in Outlook on the web.

## Icon

`Tools/make-icon.swift` draws the icon with CoreGraphics on a 1024 grid and
writes an `.iconset`. `build.sh` runs it, then `iconutil`, on every build, so no
image is committed. macOS bakes one image into the `.icns`, so an app icon
cannot follow the system appearance: this one is a dark tile in `Theme.dark`'s
colours, which reads on either desktop. The bubble and its dots sit on whole
pixels at 16 pt, so the dots stay three dots instead of blurring into a band.

## Tests

```
swift test
```

They cover the pure parts, against invented CLI output in
`Tests/SquadsMacTests/Fixtures`: decoding a line of the event stream, rendering
a message's HTML, the markup a sent message is built from with the matching that
retires the local copy, and what a background refresh keeps of what is already
on screen, how many picture fetches may run at once, what a list restored from
disk is and is not allowed to claim, and what a reaction is — built-in against
custom emote, the optimistic click, and the withdrawn reaction Teams leaves
behind with nobody on it.

`CLI.run` is tested against `/bin/cat` and `/bin/sh` rather than a fake: a body
bigger than the pipe buffer, a command that fails with a complaint, and more
runs at once than the machine has threads. Process supervision and the views are
still not tested — faking a process tree would test the fake.
