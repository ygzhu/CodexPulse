#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PATH:/Applications/ChatGPT.app/Contents/Resources"
if ! command -v node >/dev/null; then
    echo "Install Node.js or the ChatGPT desktop app to check the scripts." >&2
    exit 1
fi
for file in src/ui/*.js src/host/*.mjs; do
    node --check "$file"
done
./scripts/build.sh
CARGO_TARGET_DIR="$PWD/.build/rust" cargo test --locked --manifest-path src/metrics/Cargo.toml
/usr/bin/python3 -B -m unittest discover -s tests -v
node --test tests/*.test.mjs
swiftc -parse-as-library src/launcher/UsageSnapshot.swift src/launcher/UsageMonitor.swift \
    tests/QuotaAlerts.swift -o .build/QuotaAlerts
.build/QuotaAlerts
