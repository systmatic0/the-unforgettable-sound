#!/bin/zsh
# Builds the iPhone app and installs it on the iPhone connected to this Mac.
# Needs Xcode with your Apple ID added (Xcode ▸ Settings ▸ Accounts); a free Apple ID
# works, but then the app must be installed again every 7 days (run this again).
#   ./install.sh            build and install
#   ./renew.sh --on         let this Mac do it by itself every few days (see there)
# Your team and the app's id are kept in iPhone/local.env (not in git), made the first time:
#   TEAM=ABCDE12345         your team id (Xcode ▸ Settings ▸ Accounts ▸ your Apple ID ▸ Team)
#   BUNDLE_ID=…             optional; by default local.unforgettablesound.iphone.<team>,
#                           as an app id can belong to one team only. The Mac app finds either.
set -e
cd "${0:A:h}"
BUILD="$HOME/Library/Caches/UTS-iPhone-build"
# One at a time (renew.sh runs this by itself too).
zmodload zsh/system
: >> "$BUILD.lock"
zsystem flock -t 0 "$BUILD.lock" || { echo "Already installing."; exit 1; }
[[ -f local.env ]] && source ./local.env
if [[ -z "$TEAM" ]]; then
  # The team of the Apple Development certificate Xcode made for you (its OU field).
  TEAM="$(security find-certificate -a -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | grep -o 'OU *= *[A-Z0-9]*' | head -1 | sed 's/.*= *//')"
  if [[ -z "$TEAM" ]]; then
    echo "No team yet: open Xcode ▸ Settings ▸ Accounts, add your Apple ID (a free one works), then run this again."
    echo "Or put your team id in iPhone/local.env as TEAM=ABCDE12345."
    exit 1
  fi
  echo "TEAM=$TEAM" > local.env
  echo "Your team: $TEAM (kept in iPhone/local.env)"
fi
BUNDLE_ID="${BUNDLE_ID:-local.unforgettablesound.iphone.${(L)TEAM}}"
J="$(mktemp)"; xcrun devicectl list devices --quiet --json-output "$J" >/dev/null 2>&1 || true
DEVICE="$(/usr/bin/python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))["result"]["devices"]
p=[x for x in d if x["hardwareProperties"].get("reality")=="physical" and x["hardwareProperties"].get("platform")=="iOS"]
p.sort(key=lambda x: (x["connectionProperties"].get("tunnelState")!="connected", not x["connectionProperties"].get("transportType")))   # connected, then plugged in (not an old phone that is away)
print(p[0]["identifier"] if p else "")' "$J" 2>/dev/null)"; rm -f "$J"
if [[ -z "$DEVICE" ]]; then
  echo "No iPhone connected: plug it in with a cable, unlock it and tap Trust."
  exit 1
fi
./share.sh
APP="$BUILD/Build/Products/Release-iphoneos/UnforgettableSound.app"
rm -rf "$APP"                                  # a failed build must not install the one before
# A free Apple ID's profile lasts 7 days and Xcode keeps using it until it runs out: put it
# aside, so Xcode gets a new one with 7 full days (put back if that fails).
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
ASIDE="$(mktemp -d)"
/usr/bin/python3 - "$PROFILES" "$ASIDE" "$TEAM.$BUNDLE_ID" <<'PY'
import glob, plistlib, shutil, subprocess, sys
folder, aside, app = sys.argv[1:]
for f in glob.glob(glob.escape(folder) + "/*.mobileprovision"):
    try: d = plistlib.loads(subprocess.run(["security", "cms", "-D", "-i", f], capture_output=True).stdout)
    except Exception: continue
    if d.get("Entitlements", {}).get("application-identifier") == app and d.get("TimeToLive", 365) <= 7: shutil.move(f, aside)
PY
xcodebuild -project UnforgettableSound.xcodeproj -scheme UnforgettableSound -configuration Release \
  -destination "generic/platform=iOS" -derivedDataPath "$BUILD" -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" build | grep -E "error|warning: .*sign|BUILD" || true
if [[ ! -f "$APP/embedded.mobileprovision" ]]; then
  for f in "$ASIDE"/*.mobileprovision(N); do mv "$f" "$PROFILES/"; done
  echo "The build failed."; exit 1
fi
rm -rf "$ASIDE"
xcrun devicectl device install app --device "$DEVICE" "$APP"
# When it stops opening (renew.sh reads this).
security cms -D -i "$APP/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw - > "$BUILD/expires"
echo "Works until $(cat "$BUILD/expires") (UTC)."
echo "Installed. On the iPhone, the first time: Settings ▸ General ▸ VPN & Device Management ▸ trust your Apple ID."
