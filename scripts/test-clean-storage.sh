#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
swiftc -swift-version 6 -strict-concurrency=complete \
    NotchBuddy/Sources/App/CleanStorage.swift tests/CleanStorageTests.swift \
    -o "$WORK/tests"
"$WORK/tests"
# Compile the production model without the SwiftUI view and its application dependencies.
{
    cat NotchBuddy/Sources/App/CleanStorage.swift
    printf '\nimport Combine\nimport AppKit\n'
    awk '/^@MainActor/ { model = 1 } /^struct CleanStorageIslandView/ { exit } model { print }' \
        NotchBuddy/Sources/App/CleanStorageIslandView.swift
    cat tests/CleanStorageLifecycleTests.swift
} | swiftc -swift-version 6 -strict-concurrency=complete -parse-as-library - -o "$WORK/lifecycle"
"$WORK/lifecycle"
