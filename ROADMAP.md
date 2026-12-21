# Roadmap

The project is in developer preview. Priorities are deliberately ordered by user value and safety, not promised release dates.

## Available in preview

- Native SwiftUI/AppKit bubble, setup and settings; local model setup and reuse.
- Intel and Apple Silicon build/test/DMG release pipeline.
- Hands-free local listening with automatic turn submission, partial captions and streaming Whisper, scoped live screen/OCR, exact native commands and confirmable accessibility actions.

## Stabilize the foundation

- [ ] Physical-device acceptance on current macOS versions, Apple Silicon and Intel.
- [ ] Latency and memory benchmarks across hardware/model profiles.
- [ ] Upgrade preservation, permission lifecycle and interruption regression coverage.
- [ ] Improve accessibility trees for real applications and broaden test fixtures.
- [ ] Improve release identity with Developer ID signing and notarization.

## Local intelligence

- [ ] Event-driven perception and semantic screen-change aggregation.
- [ ] Benchmark partial transcript latency and speech endpoint detection in noise.
- [ ] Benchmark decision routing latency, model swaps and executor accuracy across the hardware profiles.
- [ ] Hardware-aware model scheduling and reproducible perception/action benchmarks.

## Community

- [ ] Establish a regular review cadence, public compatibility matrix and release notes.
- [ ] Document extension points and welcome focused contributions.
