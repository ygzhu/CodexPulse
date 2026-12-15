#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../src/metrics"

# Install wheels for the same interpreter that the macOS launcher uses.
mkdir -p vendor/encodings
/usr/bin/python3 -m pip --disable-pip-version-check install --only-binary=:all: \
    --no-compile --no-deps --upgrade --target vendor tiktoken==0.11.0 regex==2025.11.3
url=https://openaipublic.blob.core.windows.net/encodings/o200k_base.tiktoken
cache_key=$(printf '%s' "$url" | shasum -a 1 | cut -d' ' -f1)
curl -fsSL "$url" -o "vendor/encodings/$cache_key"
# tokenizer validates the vocabulary checksum before calling tiktoken.
/usr/bin/python3 -B -c 'import tokenizer'
