#!/usr/bin/env bash
# Compila el .ipa (Release, sin firmar) y lo deja SIEMPRE con el mismo nombre, sustituyendo al anterior,
# listo para instalarlo con iloader o SideStore.
#   Destino por defecto: build/DavPlayer.ipa dentro del proyecto  (cámbialo con OUTPUT=...)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${OUTPUT:-$ROOT/build/DavPlayer.ipa}"
cd "$ROOT"
xcodegen generate >/dev/null
xcodebuild -project DavPlayer.xcodeproj -scheme DavPlayer -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO build -quiet
# Empaquetado en una carpeta temporal: en build/ solo quedan la caché (DerivedData) y el .ipa final.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload" "$(dirname "$OUTPUT")"
cp -R build/DerivedData/Build/Products/Release-iphoneos/DavPlayer.app "$STAGE/Payload/"
rm -f "${OUTPUT:?}"
(cd "$STAGE" && zip -qry "$OUTPUT" Payload)
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$STAGE/Payload/DavPlayer.app/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$STAGE/Payload/DavPlayer.app/Info.plist")
echo "✅ $OUTPUT  (versión $VERSION, build $BUILD)"
