# Contributing to Slipstream

Thank you for helping build an open, native, local-first assistant. Contributors at every experience level are welcome.

## Where to start

- Reproduce or document a bug on a physical Mac, using [the device checklist](docs/DEVICE_TESTS.md).
- Improve native accessibility support, local model management, audio, OCR or inference latency.
- Add deterministic core tests, evaluation cases, or documentation.
- Review the [roadmap](ROADMAP.md) and discuss substantial architecture or interface changes in an issue before investing in a large patch.

## Development

Fork the repository and create a focused branch. On macOS 14+ install Xcode Command Line Tools and CMake to build the app. Run `swift test` before committing; that step requires a full Xcode installation (Command Line Tools alone do not include XCTest). Use `bash scripts/package.sh` to build a runnable DMG, including pinned runtime dependencies. For a slim local DMG with separately published first-run runtimes, use `SLIPSTREAM_BUNDLE_RUNTIMES=0 bash scripts/package.sh`. For local builds whose macOS permission grants survive rebuilds, run `bash scripts/local-signing.sh` once and then `SLIPSTREAM_SIGN_IDENTITY="Slipstream Local Signing" bash scripts/package.sh`. Packaging accesses the internet. CI tests both Intel and Apple Silicon and produces slim release DMGs; Linux contributors can work on docs, the static site and platform-neutral design but cannot validate the native app locally.

SwiftUI/AppKit surfaces belong in `Sources/Slipstream`; platform-neutral decisions and tests belong in `Sources/SlipstreamCore` and `Tests/SlipstreamCoreTests`. Prefer native APIs and small typed interfaces over more dependencies. Please preserve the three-surface product design.

## Pull requests

1. Explain the problem and intended behavior; link relevant issues.
2. Keep changes focused. Include a regression test when practical.
3. Report test results, architecture/macOS version, and anything not validated on a real device.
4. Include screenshots for visual changes, with sensitive data removed.
5. Do not add cloud fallback, hidden capture, unconfirmed computer actions, credentials, model weights or generated DMGs to the repo. Disclose AI-assisted changes and verify them yourself.
6. Wait for CI and review. Maintainers may request revisions before merging.

Contributions are provided under the repository's MIT license. Follow the [code of conduct](CODE_OF_CONDUCT.md). For security and privacy issues see [SECURITY.md](SECURITY.md).
