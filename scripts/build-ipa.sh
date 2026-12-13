#!/usr/bin/env bash
# Compila el .ipa (Release, sin firmar) y lo deja SIEMPRE con el mismo nombre, sustituyendo al anterior,
# listo para instalarlo con iloader o SideStore.
#   Destino por defecto: ~/Downloads/DavPlayer-instalacion/DavPlayer.ipa  (cámbialo con OUTPUT=...)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${OUTPUT:-$HOME/Downloads/DavPlayer-instalacion/DavPlayer.ipa}"
cd "$ROOT"
xcodegen generate >/dev/null
xcodebuild -project DavPlayer.xcodeproj -scheme DavPlayer -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO build -quiet
rm -rf build/ipa && mkdir -p build/ipa/Payload "$(dirname "$OUTPUT")"
cp -R build/DerivedData/Build/Products/Release-iphoneos/DavPlayer.app build/ipa/Payload/
rm -f "${OUTPUT:?}"
(cd build/ipa && zip -qry "$OUTPUT" Payload)
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" build/ipa/Payload/DavPlayer.app/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" build/ipa/Payload/DavPlayer.app/Info.plist)
echo "✅ $OUTPUT  (versión $VERSION, build $BUILD)"
