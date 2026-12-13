#!/bin/zsh
# Creates build/Postilla.ipa (unsigned) to sideload onto an iPad with AltStore,
# which signs it with your free Apple ID. Does not install anything.
set -euo pipefail
cd "$(dirname "$0")"
[ -d Frameworks/TypstBridge.xcframework ] || ./TypstBridge/build-xcframework.sh
xcodegen generate --quiet
xcodebuild -project Postilla.xcodeproj -scheme PostillaIOS -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build | grep -E "error:|BUILD" || true
rm -rf build/ipa && mkdir -p build/ipa/Payload
cp -R build/dd/Build/Products/Release-iphoneos/Postilla.app build/ipa/Payload/
(cd build/ipa && zip -qry ../Postilla.ipa Payload)
echo "Created build/Postilla.ipa"
