#!/bin/zsh
# Makes a copy of the app for another Mac (Apple Silicon and Intel, no test hook)
# and puts it in iCloud Drive/The Unforgettable Sound/Install/.
# On the other Mac: copy the app from there into Applications and open it.
set -e
cd "${0:A:h}"
NAME="The Unforgettable Sound"
OUT="$HOME/Library/Mobile Documents/com~apple~CloudDocs/$NAME/Install"
TMP="$(mktemp -d)"
APP="$TMP/$NAME.app"
BINS=()
for arch in arm64 x86_64; do
  ARGS=(-c release --scratch-path "$HOME/Library/Caches/UnforgettableSound-build-$arch" --triple $arch-apple-macosx14.0
    -Xswiftc -file-prefix-map -Xswiftc "$PWD=." -Xswiftc -gnone)      # no folder paths (they name whoever built it)
  swift build $ARGS
  BINS+=("$(swift build $ARGS --show-bin-path)/UnforgettableSound")
done
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/spotify"
lipo -create -output "$APP/Contents/MacOS/UnforgettableSound" $BINS
strip -S -x "$APP/Contents/MacOS/UnforgettableSound"
cp -R web "$APP/Contents/Resources/web"
cp spotify-css/{custom.css,album-color.js,lyrics.js,no-song-menu.js,queue-duration.js} "$APP/Contents/Resources/spotify/"
cp AppIcon.compiled/{Assets.car,AppIcon.icns} "$APP/Contents/Resources/"   # made by build.sh from AppIcon.icon
# Same Info.plist as build.sh, minus the source-folder paths (it uses its own copies).
sed -e '/WebRoot/d' -e '/SpotifyCSSDir/d' "$HOME/Applications/$NAME.app/Contents/Info.plist" > "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
if grep -rqaF "/Users/" "$APP" || grep -rqaiF "$USER" "$APP"; then
  echo "Not packaged: a folder path or your user name is inside:"; { grep -rlaF "/Users/" "$APP"; grep -rlaiF "$USER" "$APP"; } | sort -u; exit 1
fi
# Only the latest app is kept there: the one before goes to the Trash (no zips, no old copies).
mkdir -p "$OUT"
if [[ -e "$OUT/$NAME.app" ]]; then mv "$OUT/$NAME.app" "$HOME/.Trash/$NAME $(date +%d.%m\ %H.%M.%S).app"; fi
ditto "$APP" "$OUT/$NAME.app"
# --zip: also the zip for a GitHub release, in dist/
if [[ "$1" == "--zip" ]]; then
  VER="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
  mkdir -p dist
  rm -f "dist/The-Unforgettable-Sound-$VER.zip"
  ditto -c -k --keepParent "$APP" "dist/The-Unforgettable-Sound-$VER.zip"
  echo "Zipped: dist/The-Unforgettable-Sound-$VER.zip"
fi
rm -rf "$TMP"
echo "Packaged: $OUT/$NAME.app"
