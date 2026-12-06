#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
swiftc -swift-version 6 -strict-concurrency=complete \
    NotchBuddy/Sources/App/DevToolsLogic.swift \
    NotchBuddy/Sources/App/PasswordGenerator.swift \
    tests/DevToolsAndPasswordTests.swift \
    -o "$WORK/devtools-tests"
"$WORK/devtools-tests"
