<div align="center">

<img src="docs/assets/mark.svg" width="80" alt="Slipstream">

# Slipstream

**Your Mac. Your models. Your assistant.**

A native, open-source, local-first AI assistant that understands your voice and your active window and helps you act — with your approval.

[![Download](https://img.shields.io/badge/Download-macOS%20preview-9a91ed?style=flat-square)](https://github.com/teckedd-code2save/slipstream/releases)
[![Build](https://github.com/teckedd-code2save/slipstream/actions/workflows/macos.yml/badge.svg)](https://github.com/teckedd-code2save/slipstream/actions/workflows/macos.yml)
[![macOS](https://img.shields.io/badge/macOS-14%2B-252529?style=flat-square)](https://github.com/teckedd-code2save/slipstream/releases)
[![License](https://img.shields.io/badge/license-MIT-646477?style=flat-square)](LICENSE)

[Website](https://slipstream-dun.vercel.app/) · [Download](https://github.com/teckedd-code2save/slipstream/releases) · [Documentation](docs/ARCHITECTURE.md) · [Contribute](CONTRIBUTING.md)

<img src="docs/assets/slipstream-desktop.webp" alt="Slipstream floating glass assistant design reference" width="100%">

*Original product design reference. The current native preview may differ.*

</div>

## What is Slipstream?

Slipstream brings a small, summonable glass assistant to macOS. No permanent dashboard, no account, no API key, and no cloud inference. The application combines native system capabilities with locally downloaded models.

- **Local-first:** hardware-aware model setup, resumable downloads and model reuse across app updates.
- **Voice:** on-device partial transcription where Apple Speech supports it; local Whisper fallback.
- **Live screen context:** opt-in window capture, incremental OCR and optional multimodal reasoning.
- **Native commands:** simple application launches and exact accessibility commands bypass inference.
- **Controlled execution:** proposed accessibility actions require confirmation; stale targets, repeated actions and unobserved effects stop the task.
- **Native macOS:** SwiftUI and AppKit, with builds for Apple Silicon and Intel.

Slipstream is an **early developer preview**, not a production-validated autonomous computer agent. The design is intentionally small: a floating bubble, guided setup, and settings.

## Get started

1. Download the appropriate DMG from [GitHub Releases](https://github.com/teckedd-code2save/slipstream/releases).
2. Move Slipstream to Applications and open it. Requires macOS 14 or later.
3. Choose the recommended local model, download and verify it, then grant only the permissions you want.
4. Press **Option + Space** (or Control + Space in Settings) to summon the assistant.

Apple Silicon is recommended. Intel builds pass CI, but performance and permission flows require physical-device validation. Preview DMGs are ad-hoc signed, not Developer ID signed or notarized. Only install builds you trust; do not disable Gatekeeper.

### Updating

Quit Slipstream and replace the application in Applications. **Keep `~/Library/Application Support/Slipstream`** — model weights and partial downloads are outside the app bundle. Setup detects existing models and verifies them rather than downloading them again. macOS may request permissions again after updating.

## Try it

| Request | Path |
| --- | --- |
| `open Finder` | Native application launch |
| `open Safari` | Native application launch |
| `press "Search"` | Exact accessibility target, with confirmation |
| `replace text in "Search" with "hello"` | Exact accessibility target, with confirmation |
| Ask about your front window | Opt-in screen context and local inference |

Use the window icon to attach the previously active application's front window. The microphone button starts and stops recording; review the transcript before submitting. Stop an active request from the bubble or menu bar. Drag the S logo to move the bubble; press Escape, click its close button, click outside or switch apps to dismiss it. Settings and setup dismiss the bubble before opening.

### Window and app permissions

In **System Settings → Privacy & Security**, choose the capabilities you want to test.

- **Window context** uses Screen & System Audio Recording (Screen Recording on older releases). Add Slipstream from Applications to the screen recording list. If macOS prompts you, quit and reopen the installed app.
- **App control on macOS 27.3 or later** uses System & App Protection Override. Click **+**, select Slipstream, then **Choose Apps**. Start with TextEdit and **Ask First**. If Slipstream is missing, browse to `/Applications/Slipstream.app`. For an existing entry, click its info button to review the allowed apps. The general permission indicator does not guarantee access to every app.
- **App control on earlier versions** uses Device Control and Data Access on macOS 27.0–27.2 or Accessibility on older releases.

To test, open a disposable TextEdit document, press Option + Space, and attach the window. Approve the temporary TextEdit request if you want to proceed. If the prompt interrupts the request, summon Slipstream and attach the window again. See [Apple’s guidance on choosing specific apps](https://support.apple.com/en-us/149699).

## Local models

| Profile | Model | Approx. model disk | Minimum RAM (heuristic) |
| --- | --- | ---: | ---: |
| Essential | Qwen2.5 1.5B | 1 GB | 4 GB |
| Everyday | Qwen2.5-VL 3B | 3.2 GB | 8 GB |
| Advanced | Qwen2.5-VL 7B | 6 GB | 16 GB |

Estimates rather than benchmark results. The setup wizard recommends the 7B model only at 24 GB RAM or above, and defaults to Essential on Intel. All profiles use Whisper Base (148 MB) and optional macOS system voice synthesis. Model downloads need internet; inference is local. Model weights are not bundled in the DMG.

## Architecture

```mermaid
flowchart LR
    V[Voice] --> P[Perception]
    S[Window stream + OCR + AX] --> P
    P --> R[Request router]
    R --> N[Native fast path]
    R --> D[Typed decision provider]
    D --> L[Local model]
    L --> D
    D --> C[User confirmation]
    C --> E[Native execution]
    E --> O[Observe and verify]
    O --> D
```

Read the [architecture guide](docs/ARCHITECTURE.md), [device test checklist](docs/DEVICE_TESTS.md), and [roadmap](ROADMAP.md). Dedicated decision-model inference, continuous semantic event detection and streaming Whisper are planned, not shipped.

## Build from source

On macOS with Xcode command-line tools and CMake:

```sh
git clone https://github.com/teckedd-code2save/slipstream.git
cd slipstream
swift test
bash scripts/package.sh
```

The package script downloads a pinned Ollama archive, builds whisper.cpp and creates a local DMG. Network access is required for packaging and first-run model downloads. GitHub Actions builds and tests separate Intel and Apple Silicon packages and publishes checksum-verified prereleases. See [contributing](CONTRIBUTING.md) for development workflow.

## Contributing

Contributions are welcome across Swift/macOS engineering, local inference, audio and vision, accessibility, evaluation, documentation and device testing. Start with the [roadmap](ROADMAP.md), open an [issue](https://github.com/teckedd-code2save/slipstream/issues), or read [CONTRIBUTING.md](CONTRIBUTING.md).

Report suspected vulnerabilities privately using [SECURITY.md](SECURITY.md). Keep private prompts, screenshots and credentials out of public reports.

## License

Slipstream is [MIT licensed](LICENSE). Ollama and whisper.cpp are separate MIT projects; bundled runtime license files are provided. Downloaded weights have their own terms: [Qwen2.5](https://ollama.com/library/qwen2.5), [Qwen2.5-VL](https://ollama.com/library/qwen2.5vl), and [Whisper](https://huggingface.co/ggerganov/whisper.cpp). Check the exact model license before redistribution.
