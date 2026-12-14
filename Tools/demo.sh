#!/bin/sh
# Opens the app on the invented data of Tools/demo/squads-cli and saves the
# README screenshots in docs/. Run ./build.sh first.
# The home folder is a throwaway one, so the real caches never see fake chats.
set -eu
cd "$(dirname "$0")/.."

APP=SquadsMac.app/Contents/MacOS/SquadsMac
[ -x "$APP" ] || { echo "error: run ./build.sh first" >&2; exit 1; }
mkdir -p docs

# Runs the app with one drill over a gradient, then saves that part of the
# screen as docs/<name>.png. A capture of the window alone loses the glass,
# which blurs whatever is behind it.
shoot() {
    name="$1"; shift
    home="$(mktemp -d)"
    swift Tools/demo/backdrop.swift > "$home/geometry" 2> /dev/null &
    backdrop=$!
    while [ ! -s "$home/geometry" ]; do sleep 0.2; done
    read -r x y cx cy cw ch < "$home/geometry"

    env HOME="$home" CFFIXED_USER_HOME="$home" SQUADS_CLI_BIN="$PWD/Tools/demo/squads-cli" "$@" "$APP" \
        -AppleLanguages '(en)' -AppleLocale en_GB > /dev/null 2>&1 &
    pid=$!
    sleep 4
    osascript -e "tell application \"System Events\" to tell (first process whose unix id is $pid)
        set frontmost to true
        tell window 1 to set {position, size} to {{$x, $y}, {1100, 720}}
    end tell" > /dev/null
    sleep 3
    screencapture -x -R"$cx,$cy,$cw,$ch" "docs/$name.png"

    kill "$pid" "$backdrop"
    wait "$pid" "$backdrop" 2> /dev/null || true
    rm -rf "$home"
    echo "saved docs/$name.png"
}

shoot screenshot SQUADS_MAC_CHAT="19:demo000000000000000000000001@thread.v2"
shoot screenshot-mail SQUADS_MAC_MAIL="checklist"
