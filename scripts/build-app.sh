#!/bin/sh
# Builds "Claude Ampel.app" (menu bar only, ad-hoc signed).
#
# Usage: scripts/build-app.sh [--install]
#   --install  copy the app to /Applications and (re)launch it
set -eu

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo_dir"

app_name="Claude Ampel"
bundle_id="io.github.zacdet.claude-ampel"
version="1.0.3"
out="$repo_dir/build/$app_name.app"

swift build -c release --product Ampel
bin="$(swift build -c release --show-bin-path)/Ampel"

rm -rf "$out"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
cp "$bin" "$out/Contents/MacOS/Ampel"

cat >"$out/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$app_name</string>
  <key>CFBundleDisplayName</key><string>$app_name</string>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleExecutable</key><string>Ampel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Claude Ampel selects the Terminal or iTerm2 tab of a Claude session when you click it.</string>
</dict>
</plist>
EOF

codesign --force --sign - "$out"
echo "Built: $out"

if [ "${1:-}" = "--install" ]; then
  target="/Applications/$app_name.app"
  pkill -x Ampel 2>/dev/null || true
  rm -rf "$target"
  cp -R "$out" "$target"
  open "$target"
  echo "Installed and launched: $target"
fi
