# Architecture

Slipstream is a native SwiftPM macOS application. The bubble, setup wizard and settings are SwiftUI views hosted by AppKit windows. There is no browser runtime or server account.

| Layer | Source | Responsibility |
|---|---|---|
| App shell | `App.swift`, `Bubble.swift`, `SetupView.swift`, `SettingsView.swift` | Menu, shortcut, glass surfaces |
| Orchestration | `AssistantState.swift` | Task lifecycle, permissions, cancellation, confirmations |
| Perception | `Desktop.swift`, `LiveScreen.swift`, `LiveSpeech.swift`, `ActiveSpeechSession.swift` | Window-scoped ScreenCaptureKit, OCR, AX candidates, on-device speech |
| Core | `Sources/SlipstreamCore/Core.swift` | Typed proposals, native routes, validation, bounded evidence history |
| Inference | `LocalRuntime.swift` | Private loopback Ollama, Whisper CLI, model installs |
| Packaging | `scripts/package.sh`, `.github/workflows/macos.yml` | Pinned runtimes, separate architecture builds, checksum DMGs |

## Perception and execution

1. The user initiates a request; screen access is explicitly attached. The selected window streams up to 2 FPS. Vision OCR runs off the UI thread and retains only the latest observation.
2. Native exact commands bypass inference. Other requests use a typed decision-provider boundary with the selected local model.
3. Accessibility targets must be unique/current and allowed. The user confirms each proposed accessibility action, with voice confirmation available during an active session. Exact native app launches execute directly.
4. The executor rechecks identity and permissions, verifies text readback or observes a window change, and stops on unknown or repeated effects. A changed window is not proof of task success.
5. A model-driven task can propose at most four confirmed actions. Cancellation invalidates pending work and stops capture.

An explicit active voice session uses on-device Apple Speech partial results and automatic end-of-utterance detection. When native recognition is unavailable, local Whisper decodes short speech chunks. The session pauses during inference and spoken output, then resumes; hidden-bubble requests require a wake phrase. No screen capture or inference is started by idle ambient speech. Continuous semantic screen-change interpretation, fully streaming Whisper and dedicated decision-model inference are planned.

## Storage and privacy

Model files and partial downloads reside under `~/Library/Application Support/Slipstream`. Short conversation context is held in memory only and clearable; no persistent chat history or telemetry is implemented. The local server binds to a private random loopback port. Screen/audio should not be attached unless the user wants them included. Screen content never grants authority to execute instructions. Do not use this early preview for sensitive or irreversible actions without independent verification.

## Build and device verification

Run `swift test` and `bash scripts/package.sh` on macOS. CI verifies compiled architecture, runtime smoke tests and DMG checksums, but cannot replace [physical device testing](DEVICE_TESTS.md).
