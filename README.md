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
- **Voice:** hands-free listening on launch with microphone access, live captions, automatic turn submission, spoken answers, and streaming local Whisper with Apple Speech available in Voice.
- **Live screen context:** opt-in window capture, incremental OCR and optional multimodal reasoning.
- **Native commands:** open, switch, hide, quit, search and chain named apps. Exact commands bypass inference.
- **Controlled execution:** confirm inferred plans and most accessibility actions. Explicit navigation can run directly when a unique control matches.
- **Native macOS:** SwiftUI and AppKit, with builds for Apple Silicon and Intel.

Slipstream is an **early developer preview**, not a production-validated autonomous computer agent. The design is intentionally small: a floating bubble, guided setup, and settings.

## Architecture

Slipstream first checks whether it already knows the command. For everything else, a small local model chooses the type of task. The selected executor model plans the steps. Native macOS code checks and carries out each action. Conversation is read-only.

```mermaid
flowchart TD
    A[Voice or typed request] --> B{Exact command?}
    B -->|Yes| G{Safety checks}
    B -->|No| C[Fast decision model]
    C --> D[Executor model]
    W[Optional window context] -->|Screen tasks| D
    D -->|Answer| R[Reply]
    D -->|Proposed action| G
    G -->|Allowed| E[Native macOS executor]
    G -->|Needs approval| H[Ask for confirmation]
    H -->|Confirmed| E
    G -->|Blocked| X[Stop and explain]
    E --> V[Check the result]
    V -->|Next screen step| D
    V -->|Finished| R
```

**“Open Chrome, search for Swift concurrency, then open Rider.”**

Slipstream recognizes the command directly, checks the steps and locates both apps. It sends the search to Chrome and opens Rider. Direct quit commands use normal macOS termination and preserve save prompts.

[How the models and safety checks work](docs/ARCHITECTURE.md) · [Test on a Mac](docs/DEVICE_TESTS.md) · [Roadmap](ROADMAP.md)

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
| `I need to send a mail` | Request a blank draft in the default mail app. Nothing is sent. |
| `I need to pair my headphones` | Open Bluetooth settings without changing them |
| `Schedule a meeting` | Open Calendar without creating an event |
| `open Finder` | Native application launch |
| `open Chrome, search for Swift concurrency, then open Rider` | Send a Google query to Chrome and launch Rider |
| `open Notes, then click New Note` | Wait for Notes, check its controls and ask before clicking. Requires window context and Accessibility. |
| `switch to VS Code` | Activate a running editor |
| `quit Xcode` | Request a normal quit directly |
| `hide Slack` | Hide a running app |
| `press "Search"` | Exact accessibility target, with confirmation |
| `replace text in "Search" with "hello"` | Exact accessibility target, with confirmation |
| Ask about your front window | Opt-in screen context and local inference |

Web searches send your query to Google through the specified browser or your default browser. A search handoff does not verify the loaded results. To stream the active window during a voice session, enable **Settings → Voice → Stream window while listening**. The stream follows focus even when the bubble is hidden. Stop listening to end it.

### Voice and window controls

- After setup, launch Slipstream and say **“Hey Slippy”** or **“Hey Slippy, open Chrome.”** With microphone access, listening starts in the menu bar and the bubble stays hidden until summoned. The mic icon shows an active session. Speech is transcribed locally, and hidden-bubble requests require the wake phrase. Turn off **Settings → Voice → Listen on launch** to start manually. Stopping from the menu bar lasts until you restart listening or relaunch the app.
- Say “confirm” or “cancel” when prompted. Say “stop” during inference to interrupt the task, or “stop listening” to end the session. Use the menu bar while Slipstream is speaking.
- Window context defaults on for voice and text when permission is available. The window icon and **Settings → Voice** share one saved preference. Turning it off stops any window stream. Continuous streaming remains opt-in.
- Drag the S logo to move the bubble. Escape, the close button and outside clicks dismiss it. Dismissing the bubble leaves an active listening session running.
- For control interaction, grant **Privacy & Security → Accessibility**. System & App Protection Override is unnecessary.

## Local models

Setup downloads **Qwen2.5 0.5B** for fast decisions (about 400 MB). Existing users can add it in **Settings → Models**. Slipstream uses local rules if the decision model is missing or times out. Choose one executor profile below.

| Profile | Model | Approx. model disk | Minimum RAM (heuristic) |
| --- | --- | ---: | ---: |
| Essential | Qwen2.5 1.5B | 1 GB | 4 GB |
| Everyday | Qwen2.5-VL 3B | 3.2 GB | 8 GB |
| Advanced | Qwen2.5-VL 7B | 6 GB | 16 GB |

Estimates rather than benchmark results. The setup wizard recommends the 7B model only at 24 GB RAM or above, and defaults to Essential on Intel. All profiles use Whisper Base (148 MB) and optional macOS system voice synthesis. Model downloads need internet; inference is local. Model weights are not bundled in the DMG.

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
