# Contributing

Build the development version on an Apple Silicon Mac running macOS 14 or later with Xcode Command Line Tools and stable Rust installed through `rustup`. Testing the actual desktop integration requires the compatible desktop app described in the [README](README.md).

1. Run `./scripts/prepare.sh` online on the Mac. It adds `x86_64-unknown-linux-musl` and `aarch64-unknown-linux-musl` to the active Rust toolchain, downloads the checksum-pinned Zig archive into `.build/` and fetches the [locked Rust dependencies](src/metrics/Cargo.lock) for all three targets.
2. Run `./scripts/check.sh`. It builds an ad hoc signed app and checks Rust, JavaScript and Swift code. The developer tools’ `/usr/bin/python3` tests the packaged commands with synthetic logs. See the [demo instructions](docs/architecture.md#local-ui-demo) for UI changes.
3. For remote changes, check authorization, identity changes, connection errors and revocation with isolated fixtures. Verify dashboard and composer source selection separately. Cross-compilation checks the format of each Linux binary. Exercise each on a compatible Linux test environment before claiming runtime support.

The [Linux build](scripts/linux.sh) uses Zig for the bundled SQLite C library and Rust’s linker for static musl executables. The packaging script writes the app version and per-architecture SHA-256 digests to `Contents/Resources/remote/manifest.json` before signing. The Linux hosts do not need to download build tools.

Use synthetic fixtures. Keep local paths, personal identifiers, chats, authentication data, logs, SSH configuration, remote grants and quota screenshots out of commits and issue reports. For UI changes check hover, switching conversations, narrow layouts and Escape. Include what you tested in the pull request.

## Release checklist

1. Update the versions in `src/launcher/Info.plist` and `src/metrics/Cargo.toml`, refresh the lockfile and update the changelog.
2. Rebuild from a fresh checkout, run the checks and test with a compatible ChatGPT client.
3. Run `./scripts/package.sh` for a local ZIP and checksum in `dist/`. Check both bundled Linux executables against the manifest and verify the macOS app signature after extracting the ZIP.
4. Pushing a matching version tag such as `v0.1.0` runs the draft workflow. Review third-party redistribution terms, the packaged `pulse-core` architecture and signature, Developer ID signing and notarization before publishing any binary. The automated build uses an ad hoc signature.
5. On the signing Mac, download the exact reviewed ZIP and `.zip.sha256` from the draft into `dist/`. Run `swift scripts/sign-update.swift dist/Codex-Pulse-vX.Y.Z-arm64.zip` with the release version substituted. Attach the resulting `.zip.sig` to the same draft. Check all three assets and provide Chinese release notes before publication. Rebuilding the ZIP requires a new checksum and signature.

The signature covers the exact bytes from `shasum -a 256` in the archive directory. The private Ed25519 key stays outside CI and the checkout at `~/.config/codex-pulse-release/ed25519`. Keep an encrypted backup. Only for a new independent distribution, run `swift scripts/sign-update.swift generate` once and pin the printed public key in `PulseUpdatePublicKey` before building the first release. Clients trust the key in their installed app.
