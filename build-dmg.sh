#!/bin/sh
set -eu
cd "$(dirname "$0")"

# Build a fresh bundle separately from the app that may be running in dist.
mkdir -p dist
staging=$(mktemp -d "$PWD/dist/.pulsebar-dmg.XXXXXX")
trap 'rm -rf "$staging"' EXIT
trap 'exit 1' HUP INT TERM
contents="$staging/contents"
./build-app.sh "$contents"

app="$contents/PulseBar.app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
arch=$(lipo -archs "$app/Contents/MacOS/pulsebar")
output="$PWD/dist/PulseBar-$version-$arch.dmg"
ln -s /Applications "$contents/Applications"
hdiutil create -fs HFS+ -format UDZO -volname PulseBar -srcfolder "$contents" "$staging/PulseBar.dmg"
hdiutil verify "$staging/PulseBar.dmg"
mv -f "$staging/PulseBar.dmg" "$output"
echo "$output"
