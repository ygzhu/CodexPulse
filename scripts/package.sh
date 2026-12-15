#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app=".build/Codex PowerTools.app"
codesign --verify --strict "$app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
archive="Codex-PowerTools-v$version-arm64.zip"
mkdir -p dist
ditto -c -k --norsrc --keepParent "$app" "dist/$archive"
cd dist
shasum -a 256 "$archive" > "$archive.sha256"
shasum -a 256 -c "$archive.sha256"
