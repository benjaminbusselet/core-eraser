#!/bin/bash
# Builds the app's engine with its tests, then runs them. Usage: tests/run-tests.sh
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/tests/Tests.swift" "$TMP/main.swift"
swiftc -swift-version 5 "$ROOT"/app/Sources/Engine/*.swift "$TMP/main.swift" -o "$TMP/tests"
"$TMP/tests" "$ROOT"
