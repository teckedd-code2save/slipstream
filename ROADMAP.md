# Roadmap

The project is in developer preview. Priorities are deliberately ordered by user value and safety, not promised release dates.

## Product scope

Slipstream is intended to be a **general, local-first desktop computer agent**, not only a macOS voice and window assistant. Platform-neutral routing, planning, bounded context, safety, and execution contracts live in `Sources/SlipstreamCore`. macOS speech, screen capture, and Accessibility are optional adapters; other desktop and mobile platforms can supply their own executors without treating model output as authority.

Separate native Android and iOS apps remain part of the product direction, with on-device inference and voice control. Android validation targets a Samsung Galaxy Z Fold 6. The iPhone model and detailed voice command scope are still to be confirmed; a PWA or Mac-companion backend is not a substitute for those native apps.

## Available in preview

- Native SwiftUI/AppKit bubble, setup and settings; local model setup and reuse.
- Intel and Apple Silicon build/test/DMG release pipeline.
- Hands-free local listening with automatic turn submission, partial captions and streaming Whisper, scoped live screen/OCR, exact native commands and confirmable accessibility actions.

## Stabilize the foundation

- [ ] Connect `AgentContract.swift` to the existing planner and macOS executor without changing current safety behavior.
- [ ] Add Windows and Linux desktop adapters using the shared contracts.
- [ ] Deliver separate native Android and iOS apps with on-device inference and voice control; validate Android on a Samsung Galaxy Z Fold 6. Confirm the iPhone model and detailed voice command scope first.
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
