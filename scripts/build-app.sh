#!/usr/bin/env bash
# Builds build/Peek.app, ad-hoc signed.
#   ./scripts/build-app.sh            release build
#   CONFIG=debug ./scripts/build-app.sh
#   ./scripts/build-app.sh --install  also copy to /Applications (or ~/Applications)
#   ./scripts/build-app.sh --with-diagrams  include Mermaid diagrams (adds about 5.5 MB)
set -euo pipefail
INSTALL=0 DIAGRAMS=0
for arg in "$@"; do
  case $arg in
    --install) INSTALL=1 ;;
    --with-diagrams) DIAGRAMS=1 ;;
    *) echo "unknown option: $arg" >&2; exit 1 ;;
  esac
done
cd "$(dirname "$0")/.."
CONFIG=${CONFIG:-release}
VERSION=$(sed -n 's/.*static let version = "\(.*\)"/\1/p' Sources/Peek/main.swift)

swift build -c "$CONFIG" --product Peek
BIN=$(swift build -c "$CONFIG" --show-bin-path)

APP=build/Peek.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Peek" "$APP/Contents/MacOS/Peek"
cp -R Resources/. "$APP/Contents/Resources/"
if [[ $DIAGRAMS == 0 ]]; then
  # Diagrams are an optional module: leave out its files and its one <script> line.
  rm -rf "$APP/Contents/Resources/modules/diagrams."* "$APP/Contents/Resources/vendor/mermaid"
  sed -i '' '/modules\/diagrams\.js/d' "$APP/Contents/Resources/viewer.html"
fi
cp Icon/Assets.car Icon/Peek.icns "$APP/Contents/Resources/"   # from scripts/build-icon.sh

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.andples.peek</string>
  <key>CFBundleName</key><string>Peek</string>
  <key>CFBundleDisplayName</key><string>Peek</string>
  <key>CFBundleExecutable</key><string>Peek</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>Peek</string>
  <key>CFBundleIconName</key><string>Peek</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Markdown document</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array><string>net.daringfireball.markdown</string></array>
    </dict>
  </array>
  <key>UTImportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>net.daringfireball.markdown</string>
      <key>UTTypeDescription</key><string>Markdown document</string>
      <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
      <key>UTTypeTagSpecification</key>
      <dict>
        <key>public.filename-extension</key>
        <array><string>md</string><string>markdown</string><string>mdown</string><string>mkd</string><string>mkdn</string></array>
      </dict>
    </dict>
  </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
echo "built $APP ($VERSION$([[ $DIAGRAMS == 1 ]] && echo ", with diagrams"))"

if [[ $INSTALL == 1 ]]; then
  DEST=/Applications
  [[ -w $DEST ]] || DEST="$HOME/Applications"
  mkdir -p "$DEST"
  # quit a running copy so the new one starts fresh
  osascript -e 'tell application id "com.andples.peek" to quit' >/dev/null 2>&1 || true
  rm -rf "$DEST/Peek.app"
  cp -R "$APP" "$DEST/"
  # so `open -a Peek` and Finder use the installed copy, not this build folder's
  "$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
  "$LSREGISTER" -f "$DEST/Peek.app" || true
  echo "installed $DEST/Peek.app"
fi
