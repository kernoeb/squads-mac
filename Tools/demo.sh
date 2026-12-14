#!/bin/sh
# Opens the app on the invented data of Tools/demo/squads-cli and saves the
# README screenshots in docs/. Run ./build.sh first.
# The home folder is a throwaway one, so the real caches never see fake chats.
set -eu
cd "$(dirname "$0")/.."

APP=SquadsMac.app/Contents/MacOS/SquadsMac
[ -x "$APP" ] || { echo "error: run ./build.sh first" >&2; exit 1; }
mkdir -p docs

# Prints the id of the window the given process owns.
window_of() {
    swift -e "import CoreGraphics
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in all where (w[kCGWindowOwnerPID as String] as? Int) == $1 && (w[kCGWindowLayer as String] as? Int) == 0 {
    print(w[kCGWindowNumber as String]!); break
}"
}

# Runs the app with one drill, then saves its window as docs/<name>.png.
shoot() {
    name="$1"; shift
    home="$(mktemp -d)"
    env HOME="$home" CFFIXED_USER_HOME="$home" SQUADS_CLI_BIN="$PWD/Tools/demo/squads-cli" "$@" "$APP" \
        -AppleLanguages '(en)' -AppleLocale en_GB > /dev/null 2>&1 &
    pid=$!
    sleep 4
    osascript -e "tell application \"System Events\" to tell (first process whose unix id is $pid) \
        to tell window 1 to set {position, size} to {{60, 60}, {1100, 720}}" > /dev/null
    sleep 4
    screencapture -x -o -l "$(window_of "$pid")" "docs/$name.png"
    kill "$pid"
    wait "$pid" 2> /dev/null || true
    rm -rf "$home"
    echo "saved docs/$name.png"
}

shoot screenshot SQUADS_MAC_CHAT="19:demo000000000000000000000001@thread.v2"
shoot screenshot-mail SQUADS_MAC_MAIL="checklist"
