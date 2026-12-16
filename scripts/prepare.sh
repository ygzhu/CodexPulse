#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v rustup >/dev/null || ! command -v cargo >/dev/null; then
    echo "Install stable Rust with Cargo from https://rustup.rs and reopen your terminal." >&2
    exit 1
fi
source scripts/linux.sh
prepare_linux
cargo fetch --locked --manifest-path src/metrics/Cargo.toml --target aarch64-apple-darwin \
    --target x86_64-unknown-linux-musl --target aarch64-unknown-linux-musl
