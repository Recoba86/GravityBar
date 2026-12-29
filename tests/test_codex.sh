#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
swiftc -warnings-as-errors menubar-app/CodexAccount.swift tests/CodexAccountTests.swift -o "$build/accounts"
"$build/accounts"
swiftc -warnings-as-errors menubar-app/Codex{Account,Model,Profiles,Refresh,T3Sync,Transport}.swift tests/CodexLoginTests.swift -o "$build/login"
"$build/login"
