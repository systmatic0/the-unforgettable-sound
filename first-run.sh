#!/bin/zsh
# Tries the app as someone who has just installed it, as often as you like, without touching
# your own library: a test copy, "UTS Test", that runs beside the real app and shares nothing
# with it (UTSProfile "test" in its Info.plist; see isTestCopy in Models.swift):
#   - its own bundle id, so its own preferences, Spotify and Last.fm logins, Apple Music permission
#   - its own folders: ~/Library/Application Support/The Unforgettable Sound Test (the library
#     too, never iCloud) and ~/Library/Caches/The Unforgettable Sound Test
#   - no iPhone remote, its own test hook (local.uts.debug.test)
# Your music files are only read (the intro's folder adds them where they are).
#
#   ./first-run.sh           build, wipe the test copy, open it: the first start again
#   ./first-run.sh --keep    open the test copy as you left it (no wipe)
#   ./first-run.sh --wipe    only wipe it (and quit it)
#   NOBUILD=1 ./first-run.sh   use the app built last (~/Applications), no build
set -e
cd "${0:A:h}"
NAME="The Unforgettable Sound"
BID="local.unforgettable-sound.test"
DATA="The Unforgettable Sound Test"
TEST="$HOME/Library/Caches/UnforgettableSound-test/UTS Test.app"

quit_test() {
  osascript -e "tell application id \"$BID\" to quit" >/dev/null 2>&1 || true
  for i in {1..20}; do pgrep -f "$TEST/Contents/MacOS" >/dev/null || return 0; sleep 0.3; done
  pkill -f "$TEST/Contents/MacOS" || true
}

wipe() {
  quit_test
  defaults delete "$BID" >/dev/null 2>&1 || true
  rm -rf "$HOME/Library/Application Support/$DATA" "$HOME/Library/Caches/$DATA" \
    "$HOME/Library/WebKit/$BID" "$HOME/Library/Caches/$BID" "$HOME/Library/HTTPStorages/$BID" \
    "$HOME/Library/HTTPStorages/$BID.binarycookies" "$HOME/Library/Saved Application State/$BID.savedState"
  tccutil reset MediaLibrary "$BID" >/dev/null 2>&1 || true      # asks for Apple Music again
  echo "Wiped the test copy."
}

case "$1" in
  --wipe) wipe; exit 0 ;;
  --keep) ;;
  *) [[ -z "$NOBUILD" ]] && ./build.sh; wipe ;;
esac

if [[ "$1" != "--keep" || ! -d "$TEST" ]]; then
  quit_test
  rm -rf "$TEST"; mkdir -p "${TEST:h}"
  cp -R "$HOME/Applications/$NAME.app" "$TEST"
  P="$TEST/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string "$BID" "$P"
  plutil -replace CFBundleName -string "UTS Test" "$P"
  plutil -replace CFBundleDisplayName -string "UTS Test" "$P"
  plutil -replace UTSProfile -string test "$P"
  # As someone else's copy: its own web files, not this folder's (which is in iCloud Drive)
  plutil -remove WebRoot "$P" 2>/dev/null || true
  plutil -remove SpotifyCSSDir "$P" 2>/dev/null || true
  codesign --force --sign - "$TEST" >/dev/null 2>&1
fi
(cd "$HOME" && open -n "$TEST")      # (from home: started in an iCloud Drive folder, macOS would ask the test copy for iCloud access)
echo "Opened the test copy: $TEST"
