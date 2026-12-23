#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
name=InteractiveAITouchabar
output_dir="${IAT_BUILD_DIR:-$PWD/dist}"
mkdir -p "$output_dir"
output_dir=$(cd "$output_dir" && pwd -P)
target="$output_dir/$name.app"
swift build "$@" --configuration release --product "$name"
bin_dir=$(swift build "$@" --configuration release --show-bin-path)

staging=$(mktemp -d "$output_dir/.build.XXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/$name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -X "$bin_dir/$name" "$app/Contents/MacOS/$name"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.interactiveaitouchabar.app</string>
    <key>CFBundleName</key><string>Interactive AI Touchbar</string>
    <key>CFBundleExecutable</key><string>InteractiveAITouchabar</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.8.0</string>
    <key>CFBundleVersion</key><string>12</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
cp -X NOTICE "$app/Contents/Resources/"
cp -X scripts/hooks.py "$app/Contents/Resources/hooks.py"
mkdir -p "$app/Contents/Resources/Logos"
cp -X Assets/Logos/*.png "$app/Contents/Resources/Logos/"
mkdir -p "$app/Contents/Resources/Pets"
cp -X Assets/Pets/naiwa.png "$app/Contents/Resources/Pets/"
cp -X Assets/Pets/NAIWA-LICENSE.txt "$app/Contents/Resources/Pets/"
codesign --force --sign - "$app"
if [[ -L "$target" ]]; then
    printf 'Refusing to replace symlink %s\n' "$target" >&2
    exit 1
fi
if [[ -d "$target" ]]; then mv "$target" "$staging/previous.app"; fi
publish() {
    mv "$app" "$target" || return 1
    # Finder or cloud storage can attach metadata when moving a newly signed bundle.
    xattr -dr com.apple.FinderInfo "$target" 2>/dev/null || true
    codesign --verify --strict "$target"
}
if ! publish; then
    if [[ ! -d "$app" ]]; then mv "$target" "$staging/invalid.app"; fi
    if [[ -d "$staging/previous.app" ]] && ! mv "$staging/previous.app" "$target"; then
        trap - EXIT
        printf 'Previous bundle kept at %s/previous.app\n' "$staging" >&2
    fi
    exit 1
fi
printf '\nBuilt %s\n' "$target"
