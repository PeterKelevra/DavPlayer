#!/usr/bin/env bash
# Publica una versión nueva de DavPlayer:
#   1. actualiza la versión en project.yml
#   2. compila el .ipa (Release, sin firmar: SideStore lo firma con el Apple ID de cada usuario)
#   3. compila la .apk de Android (misma versión, firmada con android/davplayer-release.jks)
#   4. crea la release en GitHub con el .ipa y la .apk
#   5. añade la versión a source.json (la Source de SideStore) y lo sube
#
# Uso: scripts/release.sh <versión> "<novedades>"
#   ej: scripts/release.sh 0.3.0 "Subtítulos automáticos en español"
set -euo pipefail

VERSION="${1:?Uso: scripts/release.sh <versión> \"<novedades>\"}"
NOTES="${2:?Falta el texto de novedades}"
REPO="PeterKelevra/DavPlayer"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Número de build = anterior + 1
BUILD=$(( $(sed -nE 's/.*CFBundleVersion: "([0-9]+)".*/\1/p' project.yml) + 1 ))
sed -i '' -E "s/CFBundleShortVersionString: \"[^\"]+\"/CFBundleShortVersionString: \"$VERSION\"/; s/CFBundleVersion: \"[0-9]+\"/CFBundleVersion: \"$BUILD\"/" project.yml
echo "▶ Versión $VERSION (build $BUILD)"

xcodegen generate >/dev/null
xcodebuild -project DavPlayer.xcodeproj -scheme DavPlayer -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO build -quiet

# El .ipa con versión (adjunto de la release) se crea en una carpeta temporal;
# además se actualiza build/DavPlayer.ipa (nombre fijo) para instalar con iloader.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
IPA="$STAGE/DavPlayer-$VERSION.ipa"
mkdir -p "$STAGE/Payload"
cp -R build/DerivedData/Build/Products/Release-iphoneos/DavPlayer.app "$STAGE/Payload/"
(cd "$STAGE" && zip -qry "DavPlayer-$VERSION.ipa" Payload)
cp "$IPA" build/DavPlayer.ipa
SIZE=$(stat -f %z "$IPA")
echo "▶ $IPA ($SIZE bytes)"

# Android: misma versión; build/DavPlayer.apk (nombre fijo) + copia con versión para la release.
APK="$STAGE/DavPlayer-$VERSION.apk"
scripts/build-apk.sh
cp build/DavPlayer.apk "$APK"

python3 - "$VERSION" "$BUILD" "$SIZE" "$NOTES" "$REPO" <<'EOF'
import json, sys, datetime
version, build, size, notes, repo = sys.argv[1:]
path = "source.json"
src = json.load(open(path))
app = src["apps"][0]
app["versions"] = [v for v in app["versions"] if v["version"] != version]
app["versions"].insert(0, {
    "version": version,
    "buildVersion": build,
    "date": datetime.date.today().isoformat(),
    "localizedDescription": notes,
    "downloadURL": f"https://github.com/{repo}/releases/download/v{version}/DavPlayer-{version}.ipa",
    "size": int(size),
    "minOSVersion": "17.0",
})
json.dump(src, open(path, "w"), ensure_ascii=False, indent=2)
open(path, "a").write("\n")
EOF

git add project.yml source.json App/Info.plist
git commit -q -m "Release $VERSION" -m "$NOTES"
git push -q
gh release create "v$VERSION" "$IPA" "$APK" --repo "$REPO" --title "DavPlayer $VERSION" --notes "$NOTES"
echo "✅ Publicada $VERSION. SideStore la mostrará como actualización (iOS); en Android, Obtainium."
