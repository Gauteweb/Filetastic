#!/bin/bash
# Bygger Filetastic.app (krever bare Command Line Tools, ikke hele Xcode).
#   ./build-app.sh              release-bygg → Filetastic.app
#   CONFIG=debug ./build-app.sh
#   ./build-app.sh --install    bygger og kopierer appen til ~/Applications
# Bygg fra en git-mappe er utviklerbygg med egen app-ID (se under). FILETASTIC_DEV=0 eller 1 overstyrer.
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${CONFIG:-release}"
# --disable-sandbox: SwiftPM kan ikke lage sin egen sandkasse inni Homebrew sin
echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG" --disable-sandbox
BIN="$(swift build -c "$CONFIG" --disable-sandbox --show-bin-path)/Filetastic"

APP="Filetastic.app"
echo "==> Setter sammen $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Filetastic"
cp Support/Info.plist "$APP/Contents/Info.plist"
# Utviklerbygg får egen app-ID og eget navn. macOS knytter tilganger som Full disktilgang til app-ID-en og
# signaturen, så da forstyrrer de ikke versjonen installert med Homebrew (som bygger fra en tarball uten .git).
INSTALL_NAME="$APP"
if [ "${FILETASTIC_DEV:-$([ -e .git ] && echo 1 || echo 0)}" = "1" ]; then
    PLIST="$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.feditastic.filetastic.dev" "$PLIST"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName Filetastic Dev" "$PLIST"
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Filetastic Dev" "$PLIST"
    INSTALL_NAME="Filetastic Dev.app"
    echo "==> Utviklerbygg: app.feditastic.filetastic.dev («Filetastic Dev»)"
fi
cp Support/AppIcon.icns Support/bakgrunn.jpg "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc-signering så appen kan startes fra Finder
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "(signering hoppet over)"

echo "==> Ferdig: $(pwd)/$APP"

if [ "${1:-}" = "--install" ]; then
    # ~/Applications krever ikke administratorrettigheter, og appen vises likevel i Launchpad og Spotlight
    DEST="$HOME/Applications"
    mkdir -p "$DEST"
    rm -rf "${DEST:?}/$INSTALL_NAME"
    cp -R "$APP" "$DEST/$INSTALL_NAME"
    echo "==> Installert i $DEST/$INSTALL_NAME"
fi
