#!/bin/zsh
# Builds the iPhone app and installs it on the iPhone connected to this Mac.
# Needs Xcode with your Apple ID added (Xcode ▸ Settings ▸ Accounts); a free Apple ID
# works, but then the app must be installed again every 7 days (run this again).
#   ./install.sh            build and install
# Your team and the app's id are kept in iPhone/local.env (not in git), made the first time:
#   TEAM=ABCDE12345         your team id (Xcode ▸ Settings ▸ Accounts ▸ your Apple ID ▸ Team)
#   BUNDLE_ID=…             optional; by default local.unforgettablesound.iphone.<team>,
#                           as an app id can belong to one team only. The Mac app finds either.
set -e
cd "${0:A:h}"
BUILD="$HOME/Library/Caches/UTS-iPhone-build"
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
xcodebuild -project UnforgettableSound.xcodeproj -scheme UnforgettableSound -configuration Release \
  -destination "generic/platform=iOS" -derivedDataPath "$BUILD" -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" build | grep -E "error|warning: .*sign|BUILD" || true
APP="$BUILD/Build/Products/Release-iphoneos/UnforgettableSound.app"
[[ -d "$APP" ]] || { echo "The build failed."; exit 1; }
xcrun devicectl device install app --device "$DEVICE" "$APP"
echo "Installed. On the iPhone, the first time: Settings ▸ General ▸ VPN & Device Management ▸ trust your Apple ID."
