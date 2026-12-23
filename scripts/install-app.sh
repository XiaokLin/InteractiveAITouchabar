#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Install at a stable per-user path, without sudo. No hook settings are
# modified automatically; the app's Connections UI handles confirmation.
target_dir="${IAT_INSTALL_DIR:-$HOME/Applications}"
if pgrep -f '/InteractiveAITouchabar.app/Contents/MacOS/InteractiveAITouchabar($| )' >/dev/null 2>&1; then
    printf 'Quit Interactive AI Touchbar before installing or upgrading.\n' >&2
    exit 1
fi
IAT_BUILD_DIR="$target_dir" ./scripts/build-app.sh "$@"
open "$target_dir/InteractiveAITouchabar.app"
printf '\nInstalled at %s/InteractiveAITouchabar.app.\n' "$target_dir"
printf 'If upgrading from dist/, repair agent hooks in Connections to point at this stable app.\n'
