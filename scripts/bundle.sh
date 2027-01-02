#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${CONFIG:-release}
SIGN_ID=${SIGN_ID:-$(security find-identity -p codesigning 2>/dev/null | awk '/"Porthole Dev"/{print $2; exit}')}
SIGN_ID=${SIGN_ID:-"-"}
LK=${LIVEKIT_SERVER:-$(command -v livekit-server || true)}
if [ -z "$LK" ] || [ ! -x "$LK" ]; then echo "livekit-server not found: brew install livekit, or set LIVEKIT_SERVER to its path" >&2; exit 1; fi
swift build ${SWIFT_JOBS:+-j "$SWIFT_JOBS"} -c "$CONFIG" --arch arm64
BIN=$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)
version_of() { sed -n "s/^public let $1 = \"\(.*\)\"\$/\1/p" Sources/PortholeCore/CLICommand.swift; }
VERSION=$(version_of portholeVersion)
BUILD=$(version_of portholeBuild)
rm -rf dist && mkdir -p dist

remove_build_paths() {
  otool -l "$1" | sed -n 's/^ *path \(.*\) (offset [0-9]*)$/\1/p' | while IFS= read -r rpath; do
    case "$rpath" in
      @*|/usr/lib/*|/System/*) ;;
      *) install_name_tool -delete_rpath "$rpath" "$1" ;;
    esac
  done
  strip -S "$1"
}

make_app() {
  local app="dist/$1.app" exe=$2 id=$3 agent=$4 icon=$5
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
  cp "assets/$icon.icns" "$app/Contents/Resources/AppIcon.icns"
  cp "$BIN/$exe" "$app/Contents/MacOS/$exe"
  cp "$BIN/porthole" "$app/Contents/MacOS/porthole"
  remove_build_paths "$app/Contents/MacOS/$exe"
  remove_build_paths "$app/Contents/MacOS/porthole"
  codesign --force --options runtime --timestamp=none -s "$SIGN_ID" "$app/Contents/MacOS/porthole"
  for fw in "$BIN"/*.framework; do [ -e "$fw" ] && cp -R "$fw" "$app/Contents/Frameworks/"; done
  install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/$exe" 2>/dev/null || true
  for b in "$BIN"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$app/Contents/Resources/"; done
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$id</string>
  <key>CFBundleName</key><string>$1</string>
  <key>CFBundleDisplayName</key><string>$1</string>
  <key>CFBundleExecutable</key><string>$exe</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><$agent/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>Porthole shares this Mac's windows with your other machines.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Porthole connects your Macs on this network.</string>
  <key>NSBonjourServices</key><array><string>_porthole._tcp</string></array>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
}

APP="dist/Porthole.app"
make_app "Porthole" porthole-host io.github.muhammademanaftab.porthole true Porthole
ln -s porthole-host "$APP/Contents/MacOS/porthole-view"
AGENTS="$APP/Contents/Library/LaunchAgents"
mkdir -p "$AGENTS"
"$BIN/porthole-host" agent-plist > "$AGENTS/io.github.muhammademanaftab.porthole.watchdog.plist"
plutil -lint -s "$AGENTS/io.github.muhammademanaftab.porthole.watchdog.plist"
WEBDST="$APP/Contents/Resources/web"
mkdir -p "$WEBDST"
find web -maxdepth 1 -type f ! -name '.*' \( -name index.html -o -name '*.js' -o -name '*.css' -o -name '*.png' -o -name '*.webmanifest' \) \
  -exec cp {} "$WEBDST/" \;
LKDST="$APP/Contents/MacOS/livekit-server"
cat "$(realpath "$LK")" > "$LKDST"
chmod 755 "$LKDST"
codesign --force --options runtime --timestamp=none -s "$SIGN_ID" "$LKDST"
cp LICENSE THIRD_PARTY.md "$APP/Contents/Resources/"
TEXTS="$APP/Contents/Resources/licences"
PACKAGES=.build/checkouts
mkdir -p "$TEXTS"
cp licences/livekit-client.txt licences/livekit-client-libraries.txt licences/livekit-ffi-libraries.txt "$TEXTS/"
cat licences/webrtc.md "$PACKAGES/webrtc-xcframework/LICENSE" > "$TEXTS/webrtc.md"
cat "$PACKAGES"/client-sdk-swift/{NOTICE,LICENSE,Sources/CLiveKitProto/LICENSE-nanopb.txt} > "$TEXTS/livekit-swift-sdk.txt"
cp "$PACKAGES/livekit-ffi-xcframework/LICENSE" "$TEXTS/livekit-ffi.txt"
LKTEXTS="$(dirname "$(realpath "$LK")")/livekit-server-licences.txt"
if [ -f "$LKTEXTS" ]; then cp "$LKTEXTS" "$TEXTS/livekit-server.txt"
else echo "Note: $LK comes without its licence texts, so this app is for your own Macs only. scripts/build-livekit.sh builds a server that has them." >&2; fi
TILEDST="$APP/Contents/Helpers/porthole-tile"
mkdir -p "$(dirname "$TILEDST")"
cp "$BIN/porthole-tile" "$TILEDST"
remove_build_paths "$TILEDST"
codesign --force --options runtime --timestamp=none -s "$SIGN_ID" "$TILEDST"

chmod -R u+w "$APP"
codesign --force --deep --options runtime --timestamp=none -s "$SIGN_ID" \
  --entitlements scripts/entitlements.plist "$APP"
echo "Built: $(ls -d dist/*.app | tr '\n' ' ')"
