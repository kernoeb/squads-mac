#!/usr/bin/env bash
# Builds SquadsMac.app. The CLI is not embedded: point SQUADS_CLI_BIN at a
# build, or install one to ~/.local/bin/squads-cli.
set -euo pipefail
cd "$(dirname "$0")"

APP="SquadsMac.app"

swift build -c release

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/SquadsMac "$APP/Contents/MacOS/SquadsMac"

# The icon is drawn from source on every build, so no image lives in the repo.
ICONSET="$(mktemp -d)/AppIcon.iconset"
swift Tools/make-icon.swift "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

CLI="${SQUADS_CLI_BIN:-$HOME/.local/bin/squads-cli}"
if [ -x "$CLI" ]; then
    # Embedded, so the bundle cannot silently fall back to an older installed
    # build whose flags it does not have.
    # The released CLI on the PATH lags the branch the app is written against,
    # and a missing flag only shows up as a reconnect loop at runtime.
    for flag in --events --include-self --report-activity; do
        if ! "$CLI" watch --help 2>&1 | grep -q -- "$flag"; then
            echo "error: $CLI has no 'watch $flag' — point SQUADS_CLI_BIN at a current build" >&2
            exit 1
        fi
    done
    # Without this the window cannot say you are here, and other people see
    # you offline for as long as it is the only client you have open.
    if ! "$CLI" users presence --help 2>&1 | grep -q -- "--set"; then
        echo "error: $CLI has no 'users presence --set' — point SQUADS_CLI_BIN at a current build" >&2
        exit 1
    fi
    # Without this, a reply with an image in it is refused.
    if ! "$CLI" chats reply --help 2>&1 | grep -q -- "--image"; then
        echo "error: $CLI has no 'chats reply --image' — point SQUADS_CLI_BIN at a current build" >&2
        exit 1
    fi
    # Without this, an image taken out of a sent message comes back.
    if ! "$CLI" chats edit --help 2>&1 | grep -q -- "--remove-images"; then
        echo "error: $CLI has no 'chats edit --remove-images' — point SQUADS_CLI_BIN at a current build" >&2
        exit 1
    fi
    # Things no flag shows: the sign-in screen drives `auth login --format
    # json`, the chat list follows the `unread` event, the read receipt needs
    # `chats receipts` and `read_upto`, `chats reply` answered 404 before 0.7.1,
    # the typing line needs `from_mri`, there since 0.7.8, and the Channels
    # tab needs `teams channels` with no team, there since 0.7.10. 0.7.11
    # reconnects a socket that died while the Mac slept, 0.7.13 splits the
    # inbox into Focused and Other with `mail list --focus`, 0.7.14
    # streams pictures and files sent with no text, 0.7.15 downloads a
    # shared file whose link you have not opened yet, 0.8.0 has `chats edit`,
    # and 0.9.0 puts images where the text names them and sends files over 4 MB.
    NEED=0.9.0
    HAVE="$("$CLI" --version 2>/dev/null | awk '{print $2}')"
    if [ "$(printf '%s\n%s\n' "$NEED" "$HAVE" | sort -V | head -1)" != "$NEED" ]; then
        echo "error: $CLI is $HAVE — the window needs $NEED or later" >&2
        exit 1
    fi
    cp "$CLI" "$APP/Contents/Resources/squads-cli"
    echo "embedded $CLI"
else
    echo "warning: no squads-cli at $CLI — the app will say so on launch" >&2
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>SquadsMac</string>
    <key>CFBundleDisplayName</key><string>Squads</string>
    <key>CFBundleIdentifier</key><string>com.kernoeb.squadsmac</string>
    <key>CFBundleExecutable</key><string>SquadsMac</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticTermination</key><true/>
</dict>
</plist>
PLIST

# The release workflow names the version and the certificate. A local build is
# 0.1.0, signed ad hoc: enough to run here, not to hand to anyone else.
plutil -replace CFBundleShortVersionString -string "${SQUADS_MAC_VERSION:-0.1.0}" "$APP/Contents/Info.plist"
SIGN="${SQUADS_MAC_SIGN:--}"
if [ -f "$APP/Contents/Resources/squads-cli" ]; then
    codesign --force --sign "$SIGN" --timestamp=none "$APP/Contents/Resources/squads-cli"
fi
if ! codesign --force --sign "$SIGN" --timestamp=none "$APP"; then
    echo "warning: signing failed — macOS may refuse to launch the app" >&2
fi

echo "built $PWD/$APP"
