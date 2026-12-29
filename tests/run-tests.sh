#!/bin/bash
# Compile le moteur de l'app avec ses tests, puis les lance. Usage : tests/run-tests.sh
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/tests/Tests.swift" "$TMP/main.swift"
swiftc -swift-version 5 "$ROOT"/app/Sources/Engine/*.swift "$TMP/main.swift" -o "$TMP/tests"
"$TMP/tests" "$ROOT"
