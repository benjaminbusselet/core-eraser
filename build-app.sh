#!/bin/bash
# Construit build/core-eraser.app, ou /Applications/Core-Eraser.app avec --install. Demande Xcode (les macros de SwiftUI ne sont pas dans les seuls outils en ligne de commande).
set -eu

ROOT="$(cd "$(dirname "$0")" && pwd -P)"
case "${1:-}" in
    "") APP="$ROOT/build/core-eraser.app" ;;
    --install) APP="/Applications/Core-Eraser.app" ;;
    *) echo "Usage: ./build-app.sh [--install]" >&2; exit 2 ;;
esac
VERSION="$(cat "$ROOT/VERSION")"
ID="io.github.benjaminbusselet.core-eraser"
SOURCES=("$ROOT"/app/Sources/*/*.swift)

# Tout est préparé à part : une erreur de compilation laisse l'app précédente en place
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
NEW="$TMP/core-eraser.app"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources" "$(dirname "$APP")"

# App universelle (puce Apple et Intel) : une compilation par architecture, réunies par lipo
JOBS=()
for ARCH in arm64 x86_64; do
    swiftc -O -swift-version 5 -parse-as-library -target "$ARCH-apple-macos13.0" "${SOURCES[@]}" -o "$TMP/$ARCH" &
    JOBS+=($!)
done
for JOB in "${JOBS[@]}"; do wait "$JOB"; done
lipo -create "$TMP/arm64" "$TMP/x86_64" -output "$NEW/Contents/MacOS/core-eraser"

# Icône : dessinée par app/icon.swift, déclinée dans toutes les tailles
swiftc -swift-version 5 "$ROOT/app/icon.swift" -o "$TMP/icon"
mkdir "$TMP/AppIcon.iconset"
"$TMP/icon" "$TMP/icon.png"
for SIZE in 16 32 128 256 512; do
    sips -z $SIZE $SIZE "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${SIZE}x${SIZE}.png" >/dev/null
    sips -z $((SIZE * 2)) $((SIZE * 2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$NEW/Contents/Resources/AppIcon.icns"

PLIST="$NEW/Contents/Info.plist"
plutil -create xml1 "$PLIST"
text() { plutil -insert "$1" -string "$2" "$PLIST"; }
text CFBundleIdentifier "$ID"
text CFBundleExecutable core-eraser
text CFBundleName Core-Eraser
text CFBundleIconFile AppIcon
text CFBundlePackageType APPL
text CFBundleShortVersionString "$VERSION"
text CFBundleVersion "$VERSION"
text LSMinimumSystemVersion 13.0
text CFBundleDevelopmentRegion fr
plutil -insert CFBundleLocalizations -json '["fr","en"]' "$PLIST"
plutil -insert CFBundleURLTypes -json "[{\"CFBundleURLName\":\"$ID\",\"CFBundleURLSchemes\":[\"core-eraser\"]}]" "$PLIST"
plutil -insert NSHighResolutionCapable -bool true "$PLIST"

# Signature avec le certificat local stable (créé par sign-setup.sh), sinon signature ad hoc
IDENTITY="core-eraser local signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    codesign --force --sign "$IDENTITY" --identifier "$ID" "$NEW"
else
    echo "Warning: no '$IDENTITY' certificate, ad hoc signature." >&2
    echo "Full Disk Access will be lost at each build. Run ./sign-setup.sh once." >&2
    codesign --force --sign - "$NEW"
fi
codesign --verify --strict "$NEW"
# Ne remplace qu'une version de cette app, jamais une autre du même nom
if [ -e "$APP" ] && [ "$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist" 2>/dev/null)" != "$ID" ]; then
    echo "Error: $APP is another app, nothing replaced." >&2
    exit 1
fi
rm -rf "$APP"
mv "$NEW" "$APP"
echo "Built $APP ($VERSION)"
