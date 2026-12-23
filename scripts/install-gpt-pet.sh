#!/bin/bash
set -euo pipefail

# Only download pinned image/manifest/license data. Never execute upstream code.
base=https://raw.githubusercontent.com/weit0529/gpt-pet/125c3da9a5dc040518e791fc3d75282aa993755f
parent="$HOME/Library/Application Support/InteractiveAITouchabar/Pets"
target="$parent/gpt-pet"
mkdir -p "$parent"
if [[ -e "$target" || -L "$target" ]]; then
    printf 'GPT-pet already exists at %s; leaving it untouched.\n' "$target"
    exit 0
fi
stage=$(mktemp -d "$parent/.gpt-pet.XXXXXX")
trap 'rm -rf "$stage"' EXIT
fetch() {
    local name="$1" expected="$2" actual
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --max-time 90 "$base/$name" -o "$stage/$name"
    actual=$(git hash-object "$stage/$name")
    if [[ "$actual" != "$expected" ]]; then
        printf 'Unexpected GPT-pet file: %s\n' "$name" >&2
        exit 1
    fi
}
fetch pet.json 597c683a33069c1371fdf7dd7e8fda1a07619f8f
fetch spritesheet.webp fa102445438746abdffb5c7da7447bdd39a57570
fetch LICENSE 1796802f3bd2a2475c5663daae769e320c289357
if [[ -e "$target" || -L "$target" ]]; then
    printf 'GPT-pet already exists at %s; leaving it untouched.\n' "$target"
    exit 0
fi
mv "$stage" "$target"
printf 'GPT-pet installed. Reopen the Interactive AI Touchbar dashboard and choose GPT-chan.\n'
