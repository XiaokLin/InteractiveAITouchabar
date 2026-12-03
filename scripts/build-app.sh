#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
name=InteractiveAITouchabar
target="$PWD/dist/$name.app"
swift build "$@" --configuration release --product "$name"
bin_dir=$(swift build "$@" --configuration release --show-bin-path)

mkdir -p dist
staging=$(mktemp -d "$PWD/dist/.build.XXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/$name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/$name" "$app/Contents/MacOS/$name"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.interactiveaitouchabar.app</string>
    <key>CFBundleName</key><string>Interactive AI Touchbar</string>
    <key>CFBundleExecutable</key><string>InteractiveAITouchabar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
cp NOTICE "$app/Contents/Resources/"
codesign --force --sign - "$app"
if [[ -d "$target" ]]; then mv "$target" "$staging/previous.app"; fi
mv "$app" "$target"
# Finder or cloud storage can attach metadata when moving a newly signed bundle.
xattr -d com.apple.FinderInfo "$target" 2>/dev/null || true
codesign --verify --strict "$target"
printf '\nBuilt %s\n' "$target"
