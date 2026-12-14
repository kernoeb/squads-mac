
## Install

You need a Mac with Apple silicon and macOS 14 or later.

1. Download `SquadsMac-macos-arm64.zip` below and unzip it.
2. Move `SquadsMac.app` to `/Applications`.
3. SquadsMac is not notarised by Apple, so macOS blocks a downloaded copy. Run this once:

   ```sh
   /usr/bin/xattr -dr com.apple.quarantine /Applications/SquadsMac.app
   ```

`SHA256SUMS` holds the checksum of the zip.

The app embeds [squads-cli](https://github.com/aymericcousaert/squads-cli) @CLI@, which is GPL-3.0. Its source is at https://github.com/aymericcousaert/squads-cli/tree/@CLI@.
