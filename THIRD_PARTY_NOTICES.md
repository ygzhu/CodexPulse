# Third-party notices

The original Codex Pulse code is covered by the [MIT license](LICENSE).

The Rust helper uses [tiktoken-rs](https://github.com/zurawiki/tiktoken-rs/tree/72a5a800651a1cea1ad609292446ba02c80e3bcd) 0.12.1 under the [MIT license](licenses/tiktoken-rs.txt). It includes code from OpenAI's [tiktoken](https://github.com/openai/tiktoken) under its [MIT license](licenses/tiktoken.txt). The crate embeds the o200k_base vocabulary with SHA-256 digest `446a9538cb6c348e3516120d7c08b09f57c36495e2acfffe59a5bf8b0cfb1a2d`.

[Cargo.lock](src/metrics/Cargo.lock) pins the Rust dependencies. During packaging the build copies their license and attribution files to `Contents/Resources/licenses`. The macOS helper links to the system SQLite library. The Linux helpers statically link [musl libc](licenses/musl.txt) and the public domain [SQLite](https://sqlite.org/copyright.html) amalgamation bundled by libsqlite3-sys.

ChatGPT, Codex and the Node.js executable used by the launcher are supplied by the user's ChatGPT installation. This independent project does not distribute that installation.
