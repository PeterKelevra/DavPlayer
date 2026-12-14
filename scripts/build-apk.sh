#!/usr/bin/env bash
# Compila la app de Android (Release, firmada) y la deja SIEMPRE como build/DavPlayer.apk,
# sustituyendo a la anterior. Usa la misma versión que iOS (project.yml).
#   Destino por defecto: build/DavPlayer.apk  (cámbialo con OUTPUT=...)
# La firma sale de android/keystore.properties + android/davplayer-release.jks (no están en git:
# guarda una copia; sin esa clave las actualizaciones no se instalan encima de la versión anterior).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${OUTPUT:-$ROOT/build/DavPlayer.apk}"
cd "$ROOT"
VERSION=$(sed -nE 's/.*CFBundleShortVersionString: "([^"]+)".*/\1/p' project.yml)
BUILD=$(sed -nE 's/.*CFBundleVersion: "([0-9]+)".*/\1/p' project.yml)
[ -f android/keystore.properties ] || { echo "❌ Falta android/keystore.properties (clave de firma)"; exit 1; }
[ -f android/local.properties ] || echo "sdk.dir=${ANDROID_HOME:-$HOME/Library/Android/sdk}" > android/local.properties
(cd android && ./gradlew -q --console=plain :core:test :app:assembleRelease -PdavVersionName="$VERSION" -PdavVersionCode="$BUILD")
mkdir -p "$(dirname "$OUTPUT")"
rm -f "${OUTPUT:?}"
cp android/app/build/outputs/apk/release/app-release.apk "$OUTPUT"
echo "✅ $OUTPUT  (versión $VERSION, build $BUILD)"
