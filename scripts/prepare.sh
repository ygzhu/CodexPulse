#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v cargo >/dev/null; then
    echo "Install stable Rust with Cargo from https://rustup.rs and reopen your terminal." >&2
    exit 1
fi
cargo fetch --locked --manifest-path src/metrics/Cargo.toml --target aarch64-apple-darwin
