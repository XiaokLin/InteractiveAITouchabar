#!/bin/bash
set -euo pipefail

# Local-only pet asset; no upstream code is executed or bundled.
url=https://raw.githubusercontent.com/caritivememory-ops/chatgpt-longniang-pet/7b1699f2224931a0e21e8e50b3e937566a9cf347/final/spritesheet-extended.webp
expected=1f6a70b5e87977c1589d7f803369647dcd342232
parent="$HOME/Library/Application Support/InteractiveAITouchabar/Pets"
target="$parent/chatgpt-longniang"
mkdir -p "$parent"
if [[ -e "$target" || -L "$target" ]]; then
    printf 'Longniang already exists at %s; leaving it untouched.\n' "$target"
    exit 0
fi
stage=$(mktemp -d "$parent/.longniang.XXXXXX")
trap 'rm -rf "$stage"' EXIT
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --max-time 90 "$url" -o "$stage/spritesheet.webp"
if [[ "$(git hash-object "$stage/spritesheet.webp")" != "$expected" ]]; then
    printf 'Unexpected Longniang sprite; installation stopped.\n' >&2
    exit 1
fi
printf '%s\n' '{"id":"chatgpt-longniang","displayName":"ChatGPT Longniang","spriteVersionNumber":2,"spritesheetPath":"spritesheet.webp"}' > "$stage/pet.json"
if [[ -e "$target" || -L "$target" ]]; then
    printf 'Longniang already exists at %s; leaving it untouched.\n' "$target"
    exit 0
fi
mv "$stage" "$target"
printf 'Longniang installed. Relaunch Interactive AI Touchbar and select it in the Codex mascot menu.\n'
