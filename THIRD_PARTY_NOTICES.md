# Third-party notices

The [MIT license](LICENSE) covers the original code in this repository. The local build also uses the following components.

| Component | License or origin | Where to find the notice |
| --- | --- | --- |
| [tiktoken 0.11.0](https://pypi.org/project/tiktoken/0.11.0/) | MIT, copyright 2022 OpenAI and Shantanu Jain | `metrics/vendor/tiktoken-0.11.0.dist-info/licenses/LICENSE` |
| [regex 2025.11.3](https://pypi.org/project/regex/2025.11.3/) | Apache-2.0 AND CNRI-Python | `metrics/vendor/regex-2025.11.3.dist-info/licenses/LICENSE.txt` |

The paths above are relative to the app’s `Contents/Resources` directory. The build copies the original wheel license files unchanged.

The regex wheel attributes its original CPython code to Secret Labs AB (1998–2001). Its license file includes the Apache text. The build also carries the [CNRI-Python text](licenses/CNRI-Python.txt) from the [SPDX license list](https://spdx.org/licenses/CNRI-Python.html).

The build downloads the [o200k_base vocabulary](https://openaipublic.blob.core.windows.net/encodings/o200k_base.tiktoken) from OpenAI and verifies its SHA-256 digest in [tokenizer.py](src/metrics/tokenizer.py). The vocabulary is outside this repository. The local app includes a cached copy. Review redistribution rights separately before sharing a binary.

ChatGPT, Codex and the bundled Node.js executable are supplied by the user's existing ChatGPT installation. The project does not redistribute that installation. This project is independent of OpenAI.
