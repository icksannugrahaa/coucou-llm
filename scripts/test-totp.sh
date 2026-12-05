#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
swiftc -swift-version 6 -strict-concurrency=complete \
    NotchBuddy/Sources/App/TOTPAuthenticator.swift tests/TOTPTests.swift \
    -o "$WORK/totp-tests"
"$WORK/totp-tests"
