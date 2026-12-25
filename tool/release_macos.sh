#!/usr/bin/env bash
# Makes the disk image of a release, signed with the Developer ID of the team
# and notarized, through the account signed in to Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v appdmg > /dev/null || { echo "appdmg is missing: npm install -g appdmg" >&2; exit 1; }

version=$(sed -n 's/^version: \([^+]*\).*/\1/p' pubspec.yaml)
out=build/macos/release
archive=$out/iolite.xcarchive
dmg=$out/iolite-$version-macos.dmg
rm -rf "$out"
mkdir -p "$out/app"

flutter build macos --release --config-only
xcodebuild archive -quiet -workspace macos/Runner.xcworkspace -scheme Runner \
  -configuration Release -destination 'generic/platform=macOS' \
  -archivePath "$archive" -allowProvisioningUpdates

xcodebuild -exportArchive -archivePath "$archive" \
  -exportOptionsPlist macos/ExportOptions.plist -exportPath "$out/upload" \
  -allowProvisioningUpdates

echo "Waiting for Apple to notarize iolite"
for _ in $(seq 60); do
  xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$out/app" \
    > "$out/notarized.log" 2>&1 && break
  sleep 30
done
xcrun stapler validate "$out/app/iolite.app" || { cat "$out/notarized.log"; exit 1; }

appdmg macos/dmg/appdmg.json "$dmg"
identity=$(security find-identity -v -p codesigning |
  awk '/Developer ID Application: .*\(936HBZB935\)/ {print $2; exit}')
codesign --sign "$identity" --timestamp "$dmg"
echo "$dmg"
