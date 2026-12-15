#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
    echo "Building requires Apple Silicon running macOS." >&2
    exit 1
fi

/usr/bin/python3 -I -B src/metrics/reader.py </dev/null

mkdir -p .build
stage=$(mktemp -d .build/package.XXXXXXXX)
trap 'rm -r "$stage"' EXIT
app="$stage/Codex PowerTools.app"
contents="$app/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources"/{host,ui,metrics} "$stage/PowerTools.iconset"
swiftc -O -target arm64-apple-macos14.0 -parse-as-library src/launcher/Launch.swift -o "$contents/MacOS/CodexPowerTools"
swift scripts/icon.swift "$stage/PowerTools.iconset"
iconutil -c icns "$stage/PowerTools.iconset" -o "$resources/PowerTools.icns"

cp src/launcher/Info.plist "$contents/"
cp src/host/*.mjs "$resources/host/"
cp src/ui/*.js src/ui/*.css "$resources/ui/"
cp src/metrics/*.py "$resources/metrics/"
ditto --norsrc src/metrics/vendor "$resources/metrics/vendor"
cp LICENSE THIRD_PARTY_NOTICES.md "$resources/"
ditto --norsrc licenses "$resources/licenses"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -d ".build/Codex PowerTools.app" ]]; then
    mv ".build/Codex PowerTools.app" "$stage/previous.app"
fi
mv "$app" .build/
echo "Built .build/Codex PowerTools.app"
