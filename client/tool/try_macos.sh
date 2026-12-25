#!/bin/bash
# Opens the packed app on a Mac as somebody would who has just got it, goes
# through its pages by key and menu, and takes pictures on the way:
#
#   bash tool/try_macos.sh build/macos/PaperBase-<version>-macos.dmg <folder for the pictures>
#
# The library it uses is one of its own, gone afterwards. The keys go to
# whatever is in front, so this is for a build machine, not for a Mac that
# somebody is working on. Fails if the app does not open, stays when it is told
# to quit, or has not kept what it was to keep.
set -uo pipefail

image=$1
shots=$(mkdir -p "$2" && cd "$2" && pwd)
work=$(mktemp -d)
export PAPERBASE_HOME=$work/library
pid=
count=0
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$work"' EXIT

fail() { echo "FAILED: $*"; exit 1; }
shot() {
  count=$((count + 1))
  screencapture -x "$shots/$(printf %02d $count)-$1.png"
}
ask() { osascript -e "tell application \"System Events\" to $1" 2>&1; }
own() { ask "tell process \"PaperBase\" to $1"; }
since() { perl -MTime::HiRes=time -e 'printf "%.2f s\n", time - $ARGV[0]' "$1"; }
now() { perl -MTime::HiRes=time -e 'print time'; }

start() {
  from=$(now)
  open -n "$work/PaperBase.app" --env "PAPERBASE_HOME=$PAPERBASE_HOME" \
    --stdout "$shots/log.txt" --stderr "$shots/log.txt"
  for _ in $(seq 60); do
    pid=$(pgrep -nx PaperBase)
    [ "$(own 'count windows')" = 1 ] && break
    sleep 0.1
  done
  [ -n "$pid" ] || fail 'it is not running'
  echo "window after $(since "$from"), in front: $(own 'get frontmost')," \
    "at $(own 'get {position, size} of window 1')"
}

ended() {
  from=$(now)
  for _ in $(seq 100); do
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "$1: gone after $(since "$from")"
      pid=
      return
    fi
    sleep 0.1
  done
  shot stuck
  fail "$1 did not end it"
}

mount=$(hdiutil attach -nobrowse -readonly "$image" | tail -1 | cut -f3-)
ditto "$mount/PaperBase.app" "$work/PaperBase.app"
hdiutil detach -quiet "$mount"

start
for moment in a b c d; do shot "start-$moment"; done
sleep 4
shot overview
echo "menus:"
osascript <<'EOF'
tell application "System Events" to tell process "PaperBase"
  set said to ""
  repeat with entry in menu bar items of menu bar 1
    set said to said & "  " & (name of entry) & ":"
    repeat with choice in menu items of menu 1 of entry
      set said to said & " " & (name of choice)
      if not (enabled of choice) then set said to said & "(off)"
    end repeat
    set said to said & linefeed
  end repeat
  return said
end tell
EOF

ask 'keystroke "2" using command down' && sleep 2 && shot library
ask 'key code 125' && sleep 2 && shot library-picked
ask 'key code 36' && sleep 4 && shot reader
ask 'key code 125 using command down' && sleep 2 && shot reader-end
ask 'keystroke "[" using command down' && sleep 2 && shot library-again
ask 'keystroke "3" using command down' && sleep 2 && shot knowledge
ask 'keystroke "4" using command down' && sleep 2 && shot review
ask 'keystroke "," using command down' && sleep 2 && shot tools
own 'click menu item "快捷键" of menu 1 of menu bar item "帮助" of menu bar 1'
sleep 2 && shot keys
ask 'keystroke "w" using command down' && sleep 2 && shot keys-closed
ask 'keystroke "o" using command down' && sleep 3 && shot file-dialog
ask 'key code 53' && sleep 1
ask 'keystroke "f" using {control down, command down}' && sleep 4 && shot full-screen
ask 'keystroke "f" using {control down, command down}' && sleep 4 && shot full-screen-left
own 'set position of window 1 to {60, 50}' && sleep 1
own 'set size of window 1 to {700, 640}' && sleep 2 && shot narrow
ask 'keystroke "q" using command down'
ended '⌘Q'
for name in library.json settings.json; do
  [ -s "$PAPERBASE_HOME/$name" ] || fail "$name was not written"
done

start
sleep 3
shot again
ask 'keystroke "w" using command down'
ended '⌘W'

crashes=$(find ~/Library/Logs/DiagnosticReports -name 'PaperBase*' 2>/dev/null)
if [ -n "$crashes" ]; then
  echo "$crashes" | while read -r file; do cp "$file" "$shots/"; done
  fail 'it crashed on the way'
fi
echo 'all of it worked'
