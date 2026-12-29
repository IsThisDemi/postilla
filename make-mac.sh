#!/bin/zsh
# Creates build/Postilla.dmg and build/Postilla-mac.zip (Apple Silicon, signed
# ad hoc: not notarized). Does not install anything.
set -euo pipefail
cd "$(dirname "$0")"
[ -d Frameworks/TypstBridge.xcframework ] || ./TypstBridge/build-xcframework.sh
xcodegen generate --quiet
xcodebuild -project Postilla.xcodeproj -scheme PostillaMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/dd \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build | grep -E "error:|BUILD" || true
APP=build/dd/Build/Products/Release/Postilla.app
# Without debug symbols, which hold the paths of this computer.
strip -S "$APP/Contents/MacOS/Postilla"
codesign -s - --force --deep "$APP"
rm -f build/Postilla-mac.zip build/Postilla.dmg
ditto -c -k --keepParent "$APP" build/Postilla-mac.zip
# The disk image shows the app next to a shortcut to Applications.
STAGE=$(mktemp -d)
ditto "$APP" "$STAGE/Postilla.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname Postilla -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ build/Postilla.dmg
rm -rf "$STAGE"
echo "Created build/Postilla.dmg and build/Postilla-mac.zip"
