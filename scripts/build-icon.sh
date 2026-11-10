#!/bin/bash
# Compile Icon/Peek.icon (made for Icon Composer: layers + icon.json) into Icon/Assets.car
# (the Liquid Glass icon) and Icon/Peek.icns (older macOS). Both are committed, so building
# the app doesn't need Xcode; run this after changing the icon. Needs Xcode's actool.
set -e
cd "$(dirname "$0")/../Icon"
out=$(mktemp -d)
xcrun actool Peek.icon --compile "$out" --app-icon Peek --enable-on-demand-resources NO \
  --development-region en --target-device mac --platform macosx --minimum-deployment-target 14.0 \
  --output-partial-info-plist "$out/partial.plist" >/dev/null
mv "$out/Assets.car" "$out/Peek.icns" .
rm -rf "$out"
echo "Icon/Assets.car Icon/Peek.icns"
