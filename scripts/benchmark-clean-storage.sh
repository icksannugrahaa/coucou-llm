#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
swiftc -O -swift-version 6 -strict-concurrency=complete \
    NotchBuddy/Sources/App/CleanStorage.swift tests/CleanStorageBenchmark.swift -o "$WORK/benchmark"
/usr/bin/time -l "$WORK/benchmark" "${1:-20000}"
