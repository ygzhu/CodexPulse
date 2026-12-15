"""Count local text with the o200k_base vocabulary bundled at build time."""

import hashlib
import os
import sys
from pathlib import Path

vendor = Path(__file__).resolve().parent / "vendor"
cache = vendor / "encodings"
vocabulary_url = "https://openaipublic.blob.core.windows.net/encodings/o200k_base.tiktoken"
vocabulary_hash = "446a9538cb6c348e3516120d7c08b09f57c36495e2acfffe59a5bf8b0cfb1a2d"
vocabulary = cache / hashlib.sha1(vocabulary_url.encode()).hexdigest()

# Reject missing or damaged files before tiktoken can attempt a download.
if hashlib.sha256(vocabulary.read_bytes()).hexdigest() != vocabulary_hash:
    raise ValueError("o200k_base vocabulary checksum mismatch")

sys.path.insert(0, str(vendor))
os.environ["TIKTOKEN_CACHE_DIR"] = str(cache)

import tiktoken

encoding = tiktoken.get_encoding("o200k_base")


def count_tokens(text: str) -> int:
    return len(encoding.encode_ordinary(text))
