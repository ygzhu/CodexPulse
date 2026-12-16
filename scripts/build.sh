#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
    echo "Building requires Apple Silicon running macOS." >&2
    exit 1
fi

export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="$PWD/.build/rust"
source scripts/linux.sh
manifest=src/metrics/Cargo.toml
# Keep local source paths out of panics in the distributed helper.
separator=$'\x1f'
flags=${RUSTFLAGS:-}
flags=${CARGO_ENCODED_RUSTFLAGS:-${flags// /$separator}}
flags="${flags:+$flags$separator}--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"
export CARGO_ENCODED_RUSTFLAGS="$flags$separator--remap-path-prefix=$PWD=/project"
cargo build --release --locked --manifest-path "$manifest"

mkdir -p .build
stage=$(mktemp -d .build/package.XXXXXXXX)
trap 'rm -r "$stage"' EXIT
app="$stage/Codex Pulse.app"
contents="$app/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources"/{host,ui,bin} "$stage/Pulse.iconset"
swiftc -O -target arm64-apple-macos14.0 -parse-as-library src/launcher/*.swift -o "$contents/MacOS/CodexPulse"
swift scripts/icon.swift "$stage/Pulse.iconset"
iconutil -c icns "$stage/Pulse.iconset" -o "$resources/Pulse.icns"

cp src/launcher/Info.plist "$contents/"
cp src/host/*.mjs src/host/*.sh "$resources/host/"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$contents/Info.plist")
build_linux "$manifest" "$resources/remote" "$version"
cp src/ui/*.js src/ui/*.css "$resources/ui/"
cp "$CARGO_TARGET_DIR/release/pulse-core" "$resources/bin/"
codesign --force --sign - "$resources/bin/pulse-core"
cp LICENSE THIRD_PARTY_NOTICES.md "$resources/"
ditto --norsrc licenses "$resources/licenses"
cargo metadata --manifest-path "$manifest" --locked --offline --format-version 1 \
    --filter-platform aarch64-apple-darwin --filter-platform x86_64-unknown-linux-musl \
    --filter-platform aarch64-unknown-linux-musl | /usr/bin/python3 -I -B scripts/copy_licenses.py "$resources/licenses"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -d ".build/Codex Pulse.app" ]]; then
    mv ".build/Codex Pulse.app" "$stage/previous.app"
fi
mv "$app" .build/
echo "Built .build/Codex Pulse.app"
