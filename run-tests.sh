#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
testdir="$(mktemp -d)"
trap 'rm -rf "$testdir"' EXIT
sources=()
for file in Sources/*.swift; do
    [[ "$file" == "Sources/AppMain.swift" ]] || sources+=("$file")
done
swiftc -module-cache-path ".build/ModuleCache" -parse-as-library -swift-version 5 -sdk "$(xcrun --show-sdk-path)" \
    -target "$(uname -m)-apple-macosx13.0" \
    "${sources[@]}" Tests/*.swift -o "$testdir/tests"
"$testdir/tests" "$testdir"
