#!/bin/sh
# Unsigned device build -> build/VisoSwap.ipa for LiveContainer (docs/ios-app-plan.md 5.6).
set -eu
cd "$(dirname "$0")/.."
xcodegen generate
rm -rf build/VisoSwap.xcarchive build/Payload build/VisoSwap.ipa
xcodebuild -project VisoSwapiOS.xcodeproj -scheme VisoSwapiOS -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -archivePath build/VisoSwap.xcarchive CODE_SIGNING_ALLOWED=NO archive
mkdir -p build/Payload
cp -R build/VisoSwap.xcarchive/Products/Applications/VisoSwapiOS.app build/Payload/
(cd build && zip -qr VisoSwap.ipa Payload)
echo "IPA: $(pwd)/build/VisoSwap.ipa"
