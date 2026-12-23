#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
python3 -m unittest discover -s Tests -p 'test_*.py'

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

swiftc -module-cache-path "$scratch/modules" \
    Sources/InteractiveAITouchabar/TouchBarPresentationPolicy.swift \
    Sources/InteractiveAITouchabar/UsageStats.swift \
    Sources/InteractiveAITouchabar/Sessions.swift \
    Sources/InteractiveAITouchabar/Hooks.swift \
    Tests/SessionTests.swift -o "$scratch/session-tests"
"$scratch/session-tests"
