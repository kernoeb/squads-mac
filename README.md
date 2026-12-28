<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="SquadsMac icon">
</p>

<h1 align="center">SquadsMac</h1>

<p align="center">
  A native macOS window for Microsoft Teams and Outlook, built on
  <a href="https://github.com/aymericcousaert/squads-cli">squads-cli</a>.
</p>

<p align="center">
  <a href="https://github.com/kernoeb/squads-mac/actions/workflows/build.yml"><img src="https://github.com/kernoeb/squads-mac/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <a href="https://github.com/kernoeb/squads-mac/releases/latest"><img src="https://badgen.net/github/release/kernoeb/squads-mac/stable?label=release" alt="Latest release"></a>
  <img src="https://badgen.net/badge/macOS/14%2B/black?icon=apple" alt="macOS 14 or later">
  <img src="https://badgen.net/badge/Swift/6/F05138?icon=swift" alt="Swift 6">
  <a href="LICENSE"><img src="https://badgen.net/badge/licence/MIT/blue" alt="MIT licence"></a>
</p>

<p align="center">
  <img src="docs/screenshot.png" alt="SquadsMac showing a Teams chat: the sidebar lists Teams, Calendar and Mail with unread badges, then the chats; the conversation fills the right side" width="800">
</p>

## Features

- **Chats**: read, send, edit, reply and react, with images, files, bold, lists, links and code; new messages arrive live, with banners and a dock badge
- **Channels**: read the channels of every team you belong to
- **Calendar**: your week, with a banner 5 minutes before a meeting
- **Mail**: your Outlook inbox, split into Focused and Other, with remote images blocked until you ask
- **Presence**: who is available, and you shown as available while the window is open

The app makes no network calls of its own. Every request is a `squads-cli`
process, and the CLI owns sign-in and the Microsoft APIs.

<p align="center">
  <img src="docs/screenshot-mail.png" alt="SquadsMac showing the mail: the inbox in the sidebar with Focused and Other, and the open message on the right" width="800">
</p>

## Install

You need a Mac with Apple silicon and macOS 14 or later.

1. Download `SquadsMac-macos-arm64.zip` from the [latest release](https://github.com/kernoeb/squads-mac/releases/latest) and unzip it.
2. Move `SquadsMac.app` to `/Applications`.
3. The app is not notarised by Apple, so macOS blocks a downloaded copy. Run this once:

   ```sh
   /usr/bin/xattr -dr com.apple.quarantine /Applications/SquadsMac.app
   ```

The release embeds `squads-cli`, so there is nothing else to install. On first
launch, the window shows a code to enter at Microsoft's sign-in page.

## Build from source

You need Swift 6 (Xcode 16 or later) and
[`squads-cli`](https://github.com/aymericcousaert/squads-cli) 0.8.0 or later in
`~/.local/bin`, or named by `$SQUADS_CLI_BIN`.

```sh
./build.sh          # builds SquadsMac.app with the CLI inside
open SquadsMac.app
swift test          # runs the tests
```

`Tools/demo.sh` opens the app on invented data and saves the screenshots above.
[ARCHITECTURE.md](ARCHITECTURE.md) explains how the app works.

## Licence

SquadsMac is under the [MIT licence](LICENSE). It embeds
[`squads-cli`](https://github.com/aymericcousaert/squads-cli), a separate
project under GPL-3.0: if you share a built app, share the CLI's source with it.

SquadsMac is an unofficial project, not made, endorsed or supported by
Microsoft. Teams and Outlook are trademarks of Microsoft.
