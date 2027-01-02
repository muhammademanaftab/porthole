#!/bin/bash
set -uo pipefail
cd "$(dirname "$0")/.."
APP="dist/Porthole.app"
WEB="$APP/Contents/Resources/web"
failures=0

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; failures=$((failures + 1)); }
expect() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$3', got '$2')"; fi }
version_of() { sed -n "s/^public let $1 = \"\(.*\)\"\$/\1/p" Sources/PortholeCore/CLICommand.swift; }
VERSION=$(version_of portholeVersion)
plist() { plutil -extract "$2" raw -o - "$1/Contents/Info.plist" 2>/dev/null || echo "<missing>"; }

if [ ! -d "$APP" ]; then echo "$APP not found; run scripts/bundle.sh first" >&2; exit 2; fi
expect "bundle id" "$(plist "$APP" CFBundleIdentifier)" "io.github.muhammademanaftab.porthole"
expect "bundle name" "$(plist "$APP" CFBundleName)" "Porthole"
expect "starts as a menu-bar app (LSUIElement true); the Dock icon comes with a viewer window" "$(plist "$APP" LSUIElement)" "true"
expect "executable" "$(plist "$APP" CFBundleExecutable)" "porthole-host"
expect "declares the _porthole._tcp Bonjour service" "$(plist "$APP" NSBonjourServices.0)" "_porthole._tcp"
expect "carries the version in CLICommand.swift" "$(plist "$APP" CFBundleShortVersionString)" "$VERSION"
expect "carries the build number in CLICommand.swift" "$(plist "$APP" CFBundleVersion)" "$(version_of portholeBuild)"
expect "names its icon" "$(plist "$APP" CFBundleIconFile)" "AppIcon"
if [ "$(head -c 4 "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null)" = "icns" ]; then pass "bundles AppIcon.icns"; else fail "bundles AppIcon.icns"; fi
if cmp -s "$APP/Contents/Resources/AppIcon.icns" assets/Porthole.icns; then pass "uses the Porthole icon"; else fail "uses the Porthole icon"; fi
VIEWLINK="$APP/Contents/MacOS/porthole-view"
expect "porthole-view is a relative link to the app's executable" "$(readlink "$VIEWLINK" 2>/dev/null)" "porthole-host"
"$VIEWLINK" help >/dev/null 2>&1
expect "porthole-view help runs" "$?" "0"
"$VIEWLINK" ls >/dev/null 2>&1
expect "porthole-view ls without a host is a usage error" "$?" "2"
"$APP/Contents/MacOS/porthole-host" pair >/dev/null 2>&1
expect "porthole-host routes viewer commands (pair without a host is a usage error)" "$?" "2"
if "$APP/Contents/MacOS/porthole-host" help 2>/dev/null | grep -q "^  machines "; then pass "porthole-host help lists the viewer commands too"; else fail "porthole-host help lists the viewer commands too"; fi

AGENT="$APP/Contents/Library/LaunchAgents/io.github.muhammademanaftab.porthole.watchdog.plist"
aplist() { plutil -extract "$1" raw -o - "$AGENT" 2>/dev/null || echo "<missing>"; }
if [ -f "$AGENT" ]; then pass "watchdog agent plist is bundled"; else fail "watchdog agent plist is bundled"; fi
if plutil -lint -s "$AGENT" >/dev/null 2>&1; then pass "watchdog agent plist is valid"; else fail "watchdog agent plist is valid"; fi
expect "watchdog agent label matches its file name" "$(aplist Label)" "io.github.muhammademanaftab.porthole.watchdog"
expect "watchdog agent runs the host binary" "$(aplist BundleProgram)" "Contents/MacOS/porthole-host"
if [ -x "$APP/$(aplist BundleProgram)" ]; then pass "watchdog agent program exists in the bundle"; else fail "watchdog agent program exists in the bundle"; fi
expect "watchdog agent passes watchdog" "$(aplist ProgramArguments.1)" "watchdog"
expect "watchdog agent sets PORTHOLE_COMMAND=watchdog" "$(aplist EnvironmentVariables.PORTHOLE_COMMAND)" "watchdog"
expect "watchdog agent starts at login" "$(aplist RunAtLoad)" "true"
if "$APP/Contents/MacOS/porthole-host" agent-plist 2>/dev/null | cmp -s - "$AGENT"; then
  pass "bundled agent plist matches what the host binary generates"
else fail "bundled agent plist matches what the host binary generates"; fi
if [ ! -e "$APP/Contents/Library/LaunchAgents/io.github.muhammademanaftab.porthole.plist" ]; then pass "the old login agent plist is not bundled"; else fail "the old login agent plist is not bundled"; fi

for f in index.html porthole-core.js livekit-client.umd.min.js; do
  if [ -f "$WEB/$f" ]; then pass "web/$f is bundled"; else fail "web/$f is bundled"; fi
done
for f in tests dev package.json; do
  if [ -e "$WEB/$f" ]; then fail "web/$f is not bundled"; else pass "web/$f is not bundled"; fi
done
extra=$(find "$WEB" -mindepth 1 \( -type d -o -name '.*' -o ! \( -name index.html -o -name '*.js' -o -name '*.css' -o -name '*.png' -o -name '*.webmanifest' \) \) 2>/dev/null)
if [ -z "$extra" ]; then pass "web holds only servable files"; else fail "web holds only servable files: $extra"; fi

for f in LICENSE THIRD_PARTY.md; do
  if cmp -s "$APP/Contents/Resources/$f" "$f"; then pass "$f is bundled"; else fail "$f is bundled"; fi
done
TEXTS="$APP/Contents/Resources/licences"
has_text() { if grep -qs "$3" "$TEXTS/$2"; then pass "the licence of $1 is bundled"; else fail "the licence of $1 is bundled"; fi }
has_text "the LiveKit Swift SDK" livekit-swift-sdk.txt "TERMS AND CONDITIONS FOR USE"
has_text "nanopb" livekit-swift-sdk.txt "Petteri Aimonen"
has_text "livekit-client" livekit-client.txt "TERMS AND CONDITIONS FOR USE"
has_text "WebRTC" webrtc.md "The WebRTC project authors"
webrtc=$(grep -A7 '"webrtc-xcframework"' Package.resolved | sed -n 's/.*"version" : "\([0-9]*\)\..*/\1/p')
expect "the WebRTC licence texts are for the pinned WebRTC" "$(head -1 "$TEXTS/webrtc.md" 2>/dev/null)" "WebRTC m$webrtc and the libraries in it"
has_text "the LiveKit FFI" livekit-ffi.txt "TERMS AND CONDITIONS FOR USE"
ffi=$(grep -A7 '"livekit-ffi-xcframework"' Package.resolved | sed -n 's/.*"version" : "\(.*\)".*/\1/p')
expect "the texts of the libraries in the LiveKit FFI are for the pinned version" "$(head -1 "$TEXTS/livekit-ffi-libraries.txt" 2>/dev/null)" "LiveKit FFI $ffi and the libraries in it"
client=$(sed -n 's|.*/npm/livekit-client@\([0-9.]*\)/.*|\1|p' web/livekit-client.umd.min.js | head -1)
expect "the texts of the libraries in livekit-client are for the version in web" "$(head -1 "$TEXTS/livekit-client-libraries.txt" 2>/dev/null)" "livekit-client $client and the libraries in it"
if [ -f "$TEXTS/livekit-server.txt" ]; then
  has_text "livekit-server" livekit-server.txt "^=== livekit-server "
  has_text "Go" livekit-server.txt "^=== Go go"
  modules=$(LC_ALL=C grep -a $'^dep\t' "$APP/Contents/MacOS/livekit-server" | awk '{ print $2, $3 }' | sort -u)
  unlicensed=$(while IFS= read -r module; do grep -qF "=== $module: " "$TEXTS/livekit-server.txt" || echo "$module"; done <<< "$modules")
  if [ -n "$modules" ] && [ -z "$unlicensed" ]; then pass "the licence of every Go module in livekit-server is bundled"; else fail "the licence of every Go module in livekit-server is bundled (missing: $unlicensed)"; fi
else
  echo "NOTE  livekit-server came without its licence texts; scripts/package.sh will not package this app"
fi
if [ -z "$(find "$APP" ! -perm -u+w 2>/dev/null)" ]; then pass "every file is writable by its owner, so the quarantine flag can be removed"; else fail "every file is writable by its owner, so the quarantine flag can be removed"; fi

if [ -x "$APP/Contents/MacOS/livekit-server" ]; then pass "livekit-server is executable"; else fail "livekit-server is executable"; fi
if codesign --verify --strict "$APP/Contents/MacOS/livekit-server" 2>/dev/null; then pass "livekit-server signature"; else fail "livekit-server signature"; fi
TILE="$APP/Contents/Helpers/porthole-tile"
if [ -x "$TILE" ]; then pass "porthole-tile helper is executable"; else fail "porthole-tile helper is executable"; fi
if codesign --verify --strict "$TILE" 2>/dev/null; then pass "porthole-tile signature"; else fail "porthole-tile signature"; fi
if otool -L "$TILE" 2>/dev/null | tail -n +2 | grep -qv -e '^[[:space:]]*/usr/lib/' -e '^[[:space:]]*/System/Library/'; then
  fail "porthole-tile links only system libraries"
else pass "porthole-tile links only system libraries"; fi
"$TILE" >/dev/null 2>&1
expect "porthole-tile refuses to run without arguments" "$?" "2"

for app in "$APP"; do
  CLI="$app/Contents/MacOS/porthole"
  if [ -x "$CLI" ]; then pass "$(basename "$app") bundles the porthole command"; else fail "$(basename "$app") bundles the porthole command"; fi
  if codesign --verify --strict "$CLI" 2>/dev/null; then pass "$(basename "$app") porthole signature"; else fail "$(basename "$app") porthole signature"; fi
  if otool -L "$CLI" 2>/dev/null | tail -n +2 | grep -qv -e '^[[:space:]]*/usr/lib/' -e '^[[:space:]]*/System/Library/'; then
    fail "$(basename "$app") porthole links only system libraries"
  else pass "$(basename "$app") porthole links only system libraries"; fi
  version=$("$CLI" version 2>/dev/null | head -1)
  if [[ "$version" == "porthole $VERSION "* ]]; then pass "$(basename "$app") porthole version runs"; else fail "$(basename "$app") porthole version runs ($version)"; fi
  "$CLI" bogus >/dev/null 2>&1
  rc=$?
  expect "$(basename "$app") porthole refuses an unknown command" "$rc" "2"
done

stray=$(find "$APP" -type f | while IFS= read -r f; do
  otool -l "$f" 2>/dev/null | sed -n 's/^ *path \(.*\) (offset [0-9]*)$/\1/p' | grep -v -e '^@' -e '^/usr/lib/' -e '^/System/' | sed "s|^|${f#"$APP"/}: |"
done)
if [ -z "$stray" ]; then pass "no program looks for libraries outside the app and the system"; else fail "no program looks for libraries outside the app and the system: $stray"; fi
for program in MacOS/porthole-host MacOS/porthole Helpers/porthole-tile; do
  if LC_ALL=C grep -qaF "$(pwd -P)/" "$APP/Contents/$program"; then fail "$(basename "$program") carries no build machine paths"; else pass "$(basename "$program") carries no build machine paths"; fi
done
needed=$(otool -L "$APP/Contents/MacOS/porthole-host" | sed -n 's|^[[:space:]]*@rpath/\(.*\) (compatibility.*|\1|p')
missing=$(for lib in $needed; do [ -f "$APP/Contents/Frameworks/$lib" ] || echo "$lib"; done)
if [ -n "$needed" ] && [ -z "$missing" ]; then pass "every library the app links is in Contents/Frameworks"; else fail "every library the app links is in Contents/Frameworks (missing: $missing)"; fi
if otool -l "$APP/Contents/MacOS/porthole-host" | grep -q 'path @executable_path/../Frameworks '; then pass "the app looks in Contents/Frameworks"; else fail "the app looks in Contents/Frameworks"; fi

for app in "$APP"; do
  if codesign --verify --deep --strict "$app" 2>/dev/null; then pass "codesign --verify --deep --strict $app"; else fail "codesign --verify --deep --strict $app"; fi
done

if [ "$failures" -eq 0 ]; then echo; echo "Bundle checks passed."; else echo; echo "$failures bundle check(s) failed."; fi
[ "$failures" -eq 0 ]
