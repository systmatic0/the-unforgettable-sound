#!/bin/zsh
# Keeps the iPhone app working with a free Apple ID (it stops opening 7 days after each
# install): this Mac installs it again when less than 4 days are left and the iPhone is
# reachable (cable, or the same Wi-Fi if Xcode allows it).
#   ./renew.sh --on      check every hour while you're logged in (a LaunchAgent)
#   ./renew.sh --off     stop doing that
#   ./renew.sh           check once, now
# It waits while the app is open on the iPhone (installing closes it), unless under a day is left.
# What it did: ~/Library/Logs/UTS-iPhone-renew.log
SELF="${0:A}"; cd "${SELF:h}"
LABEL="local.unforgettable-sound.iphone-renew"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/UTS-iPhone-renew.log"
BUILD="$HOME/Library/Caches/UTS-iPhone-build"

case "$1" in
  --on)
    mkdir -p "${PLIST:h}"
    rm -f "$PLIST"
    plutil -create xml1 "$PLIST"
    plutil -insert Label -string "$LABEL" "$PLIST"
    plutil -insert ProgramArguments -json '[]' "$PLIST"
    plutil -insert ProgramArguments.0 -string /bin/zsh "$PLIST"
    plutil -insert ProgramArguments.1 -string "$SELF" "$PLIST"
    plutil -insert StartInterval -integer 3600 "$PLIST"
    plutil -insert RunAtLoad -bool true "$PLIST"
    plutil -insert StandardOutPath -string "$LOG" "$PLIST"
    plutil -insert StandardErrorPath -string "$LOG" "$PLIST"
    launchctl bootout "gui/$UID/$LABEL" 2>/dev/null; sleep 1
    launchctl bootstrap "gui/$UID" "$PLIST" && echo "On: checks every hour." ; exit ;;
  --off)
    launchctl bootout "gui/$UID/$LABEL" 2>/dev/null; rm -f "$PLIST"; echo "Off."; exit ;;
esac

say() { echo "$(date '+%Y-%m-%d %H:%M') $*"; }
left=0                                         # hours until it stops opening
if [[ -s "$BUILD/expires" ]]; then
  t="$(date -juf '%Y-%m-%dT%H:%M:%SZ' "$(cat "$BUILD/expires")" +%s 2>/dev/null)"
  [[ -n "$t" ]] && left=$(( (t - $(date +%s)) / 3600 ))
fi
(( left >= 96 )) && exit 0

# The same iPhone install.sh picks: one that's reachable now.
J="$(mktemp)"; xcrun devicectl list devices --quiet --timeout 20 --json-output "$J" >/dev/null 2>&1
DEVICE="$(/usr/bin/python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))["result"]["devices"]
p=[x for x in d if x["hardwareProperties"].get("reality")=="physical" and x["hardwareProperties"].get("platform")=="iOS"
   and x["connectionProperties"].get("tunnelState") in ("connected","disconnected") and x["connectionProperties"].get("transportType")]
p.sort(key=lambda x: x["connectionProperties"].get("tunnelState")!="connected")
print(p[0]["identifier"] if p else "")' "$J" 2>/dev/null)"; rm -f "$J"

if [[ -z "$DEVICE" ]]; then
  # Two days or less: say so, once a day.
  if (( left < 48 )) && [[ "$(cat "$BUILD/reminded" 2>/dev/null)" != "$(date +%F)" ]]; then
    mkdir -p "$BUILD"; date +%F > "$BUILD/reminded"
    say "No iPhone reachable, $left hours left: reminded."
    osascript -e 'display notification "Connect your iPhone to this Mac to keep the app working." with title "The Unforgettable Sound"' >/dev/null 2>&1
  fi
  exit 0
fi
if (( left >= 24 )) && xcrun devicectl device info processes --device "$DEVICE" --timeout 20 2>/dev/null | grep -q "/UnforgettableSound.app/"; then
  say "Open on the iPhone now: later."; exit 0
fi
say "Renewing ($left hours left)…"
if ./install.sh > "$BUILD.log" 2>&1; then say "Renewed: works until $(cat "$BUILD/expires") (UTC)."
else say "Failed: $(tail -1 "$BUILD.log") (all of it: $BUILD.log)"; exit 1; fi
