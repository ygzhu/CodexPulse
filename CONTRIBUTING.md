# Contributing

Build Codex Pulse on an Apple Silicon Mac running macOS 14 or later with Xcode Command Line Tools and stable Rust (`rustc` and `cargo`). The checks use Node.js 20 or later on PATH or the Node executable shipped by ChatGPT. Testing the actual desktop integration requires the compatible desktop app described in the [README](README.md).

Run `./scripts/prepare.sh` to fetch dependencies for the [Rust core](src/metrics/Cargo.toml) using `cargo fetch --locked`, then run `./scripts/check.sh`. This builds a local app, checks Rust, Node and Swift code, and uses `/usr/bin/python3` from the developer tools to test the packaged commands with synthetic logs. See the [demo instructions](docs/architecture.md#local-ui-demo) for UI changes.

Use synthetic fixtures. Keep local paths, personal identifiers, chats, authentication data, logs and quota screenshots out of commits and issue reports. For UI changes check hover, switching conversations, narrow layouts and Escape. Include what you tested in the pull request.

## Release checklist

1. Update the versions in `src/launcher/Info.plist` and `src/metrics/Cargo.toml`, refresh the lockfile and update the changelog.
2. Rebuild from a fresh checkout, run the checks and test with a compatible ChatGPT client.
3. Run `./scripts/package.sh` for a local ZIP and checksum in `dist/`.
4. Pushing a matching version tag such as `v0.1.0` runs the draft workflow. Review third-party redistribution terms, the packaged `pulse-core` architecture and signature, Developer ID signing and notarization before publishing any binary. The automated build uses an ad hoc signature.
