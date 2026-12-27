#!/bin/bash
# Builds a signed, notarized PinSaver.dmg in dist/.
#
# Requirements (once):
#   1. Local.xcconfig with DEVELOPMENT_TEAM = YOURTEAMID
#   2. A "Developer ID Application" certificate (Apple Developer Program)
#   3. Notary credentials in the keychain:
#      xcrun notarytool store-credentials PinSaver --apple-id YOU@example.com --team-id YOURTEAMID
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILE="${NOTARY_PROFILE:-PinSaver}"
TEAM="$(sed -n 's/^ *DEVELOPMENT_TEAM *= *//p' Local.xcconfig)"
[ -n "$TEAM" ] || { echo "No DEVELOPMENT_TEAM in Local.xcconfig"; exit 1; }

# Build outside the project folder: files in iCloud Drive carry attributes that break code signing.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/dmg" dist
python3 scripts/build_help.py

xcodebuild -project PinSaver.xcodeproj -scheme PinSaver -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$WORK"/PinSaver.xcarchive \
  -allowProvisioningUpdates archive

cat > "$WORK"/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$WORK"/PinSaver.xcarchive -exportPath "$WORK"/export \
  -exportOptionsPlist "$WORK"/ExportOptions.plist -allowProvisioningUpdates

cp -R "$WORK"/export/PinSaver.app "$WORK"/dmg/
ln -s /Applications "$WORK"/dmg/Applications
hdiutil create -volname PinSaver -srcfolder "$WORK"/dmg -ov -format UDZO "$WORK"/PinSaver.dmg

IDENTITY="$(security find-identity -v -p codesigning | grep "Developer ID Application" | grep "($TEAM)" | head -1 | awk '{print $2}' || true)"
if [ -n "$IDENTITY" ]; then codesign --force --sign "$IDENTITY" --timestamp "$WORK"/PinSaver.dmg; fi

xcrun notarytool submit "$WORK"/PinSaver.dmg --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$WORK"/PinSaver.dmg
spctl --assess --type open --context context:primary-signature -v "$WORK"/PinSaver.dmg || true
cp "$WORK"/PinSaver.dmg dist/PinSaver.dmg
echo "Done: dist/PinSaver.dmg"
