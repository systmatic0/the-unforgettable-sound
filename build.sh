#!/bin/zsh
# Builds ~/Applications/The Unforgettable Sound.app
# SwiftPM's build folder lives in ~/Library/Caches so it never syncs to iCloud.
set -e
cd "${0:A:h}"
SRC="${0:A:h}"
NAME="The Unforgettable Sound"
APP="$HOME/Applications/$NAME.app"
BUILD="$HOME/Library/Caches/UnforgettableSound-build"

swift build -c release --scratch-path "$BUILD" -Xswiftc -DDEBUG_HOOK
BIN="$(swift build -c release --scratch-path "$BUILD" -Xswiftc -DDEBUG_HOOK --show-bin-path)/UnforgettableSound"

# The app icon: AppIcon.icon (made for Icon Composer), compiled by Xcode's actool into
# Assets.car, which macOS draws in every icon style (default, dark, clear, tinted), and an
# AppIcon.icns for older macOS. Without Xcode, the copies compiled last time (AppIcon.compiled/).
if xcrun --find actool >/dev/null 2>&1; then
  rm -rf AppIcon.compiled && mkdir -p AppIcon.compiled
  xcrun actool AppIcon.icon --compile AppIcon.compiled --platform macosx --minimum-deployment-target 14.0 \
    --app-icon AppIcon --output-partial-info-plist AppIcon.compiled/partial.plist >/dev/null
  rm -f AppIcon.compiled/partial.plist
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/spotify"
cp "$BIN" "$APP/Contents/MacOS/UnforgettableSound"
cp -R web "$APP/Contents/Resources/web"
cp spotify-css/{custom.css,album-color.js,lyrics.js,no-song-menu.js,queue-duration.js} "$APP/Contents/Resources/spotify/"
cp AppIcon.compiled/{Assets.car,AppIcon.icns} "$APP/Contents/Resources/"
# The Last.fm API key (public) built in, from lastfm-api-key.txt: with it people only
# type their username to see their top lists. LASTFM_API_KEY=… LASTFM_SECRET=… ./build.sh
# builds in the secret too, so they can scrobble without a key of their own.
LASTFM=""
LFKEY="$(tr -cd '0-9a-fA-F' < lastfm-api-key.txt 2>/dev/null || true)"
LFSEC="$(tr -cd '0-9a-fA-F' < lastfm-api-secret.txt 2>/dev/null || true)"     # optional: connecting then scrobbles too, for everyone
if [[ ${#LFKEY} == 32 ]]; then LASTFM="  <key>LastfmAPIKey</key><string>$LFKEY</string>"; fi
if [[ ${#LFKEY} == 32 && ${#LFSEC} == 32 ]]; then LASTFM="$LASTFM
  <key>LastfmSecret</key><string>$LFSEC</string>"; fi
if [[ -n "$LASTFM_API_KEY" && -n "$LASTFM_SECRET" ]]; then
  LASTFM="  <key>LastfmAPIKey</key><string>$LASTFM_API_KEY</string>
  <key>LastfmSecret</key><string>$LASTFM_SECRET</string>"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>local.unforgettable-sound</string>
  <key>CFBundleExecutable</key><string>UnforgettableSound</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Lets the iPhone app control the music playing here, on the same Wi-Fi.</string>
  <key>NSBonjourServices</key><array><string>_uts-remote._tcp</string></array>
  <key>NSAppleMusicUsageDescription</key><string>Reads play counts and playlists from your Apple Music library when you import them.</string>
  <key>WebRoot</key><string>$SRC/web</string>
  <key>SpotifyCSSDir</key><string>$SRC/spotify-css</string>
$LASTFM
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Built: $APP"
