#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swiftc -swift-version 6 -strict-concurrency=complete \
  "$ROOT/NotchBuddy/Sources/App/SystemMonitorSnapshot.swift" \
  "$ROOT/tests/SystemMonitorTests.swift" -o "$WORK/system-monitor-tests"
"$WORK/system-monitor-tests"
