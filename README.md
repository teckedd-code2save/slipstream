<div align="center">

<img src="docs/assets/mark.svg" width="80" alt="Slipstream">

# Slipstream

**Your Mac. Your models. Your assistant.**

A native, open-source, local-first AI assistant that understands your voice and your active window and helps you act — with your approval.

[![Download](https://img.shields.io/badge/Download-macOS%20preview-9a91ed?style=flat-square)](https://slipstream-dun.vercel.app/#downloads)
[![Build](https://github.com/teckedd-code2save/slipstream/actions/workflows/macos.yml/badge.svg)](https://github.com/teckedd-code2save/slipstream/actions/workflows/macos.yml)
[![macOS](https://img.shields.io/badge/macOS-14%2B-252529?style=flat-square)](https://slipstream-dun.vercel.app/#downloads)
[![License](https://img.shields.io/badge/license-MIT-646477?style=flat-square)](LICENSE)

[Website](https://slipstream-dun.vercel.app/) · [Download](https://slipstream-dun.vercel.app/#downloads) · [Documentation](docs/ARCHITECTURE.md) · [Contribute](CONTRIBUTING.md)

<img src="docs/assets/slipstream-desktop.webp" alt="Slipstream floating glass assistant design reference" width="100%">

*Original product design reference. The current native preview may differ.*

</div>

## What is Slipstream?

Slipstream brings a small, summonable glass assistant to macOS. No permanent dashboard, no account, no API key, and no cloud inference. The application combines native system capabilities with locally downloaded models.

- **Local-first:** hardware-aware model setup, resumable downloads and model reuse across app updates.
- **Voice** starts after setup with microphone permission. A top-center waveform follows the mic. Whisper transcribes speech locally and replies appear as text.
- **Live screen context:** opt-in window capture, incremental OCR and optional multimodal reasoning.
- **App discovery** lets the local planner select installed apps using registered handlers, document formats, app categories and running state.
- **Execution** checks the proposed actions against the current inventory and verifies live Accessibility targets before acting.
- **Native macOS:** SwiftUI and AppKit, with builds for Apple Silicon and Intel.

Slipstream is an **early developer preview**, not a production-validated autonomous computer agent. The design is intentionally small: a floating bubble, guided setup, and settings.

## Architecture

Spoken and typed requests go to the same decision model. For an app task, Slipstream matches the decision to apps and handlers on this Mac. A clear match goes straight to validation. The planner handles requests that need more steps.

```mermaid
flowchart TD
    A[Voice or text] --> B{Local decision model}
    B -->|Question| C[Text reply]
    B -->|App task| D[Discover installed apps and handlers]
    B -->|Current window| E[Read available controls]
    D -->|One clear match| G
    D -->|Needs planning| F[Local planner]
    E --> F
    F --> G{Validate target and action}
    G -->|Allowed| H[Run through macOS]
    G -->|Review| I[Ask for confirmation]
    I -->|Approved| H
    G -->|Blocked| J[Explain and stop]
    H -->|More UI work| E
    H -->|Done| C
```

**“Hey Slippy, I need to send a mail.”**

The planner can select the current default mail handler and request a blank draft. Nothing is sent. Changing the default client changes the catalog on the next request.

[How the models and safety checks work](docs/ARCHITECTURE.md) · [Test on a Mac](docs/DEVICE_TESTS.md) · [Roadmap](ROADMAP.md)

## Get started

1. Choose Apple Silicon or Intel on the [download page](https://slipstream-dun.vercel.app/#downloads). The [release list](https://github.com/teckedd-code2save/slipstream/releases) includes both DMGs and their checksums. Match the revision in the filename to the S menu after launch.
2. Move Slipstream to Applications and open it. Requires macOS 14 or later.
3. Choose the recommended local model, download and verify it, then grant only the permissions you want.
4. Say **Hey Slippy** or use **Option + Space** to expand the dock.

GitHub preview DMGs use ad-hoc signatures. To distribute your own build, follow the [Developer ID and notarization guide](docs/SIGNING.md). Test microphone and window permissions on a physical Mac.

### Updating

Choose **Quit Slipstream** from the menu bar. Replace the copy in Applications, eject the disk image, then launch Slipstream from Applications. Starting in 0.2.0, compare the build ID under the S menu with the DMG filename. **Keep `~/Library/Application Support/Slipstream`** — model weights and partial downloads are outside the app bundle. Setup detects existing models and verifies them rather than downloading them again. macOS may request permissions again after updating.

## Example requests and intended outcomes

| Request | Path |
| --- | --- |
| `I need to send a mail` | Request a blank draft in the default mail app. Nothing is sent. |
| `I need to pair my headphones` | Find an appropriate settings app and inspect its controls |
| `Schedule a meeting` | Find an installed calendar tool |
| `open Finder` | Native application launch |
| `open Chrome, search for Swift concurrency, then open Rider` | Send a Google query to Chrome and launch Rider |
| `open Notes, then click New Note` | Wait for Notes, check its controls and ask before clicking. Requires window context and Accessibility. |
| `switch to VS Code` | Activate a running editor |
| `quit Xcode` | Request a normal quit directly |
| `hide Slack` | Hide a running app |
| `press "Search"` | Select a live Accessibility target for review |
| `replace text in "Search" with "hello"` | Review the text replacement |
| Ask about your front window | Opt-in screen context and local inference |

Web searches send your query to Google through the specified browser or your default browser. A search handoff does not verify the loaded results. To stream the active window during a voice session, enable **Settings → Voice → Stream window while listening**. The stream follows focus even when the bubble is hidden. Stop listening to end it.

### Voice and window controls

- Listening defaults on after setup with microphone permission. Say **“Hey Slippy”**, **“Slippy”**, **“Hey Slipstream”** or **“Slipstream”**, alone or followed by a request. The compact dock shows audio levels. The expanded panel accepts speech without a wake word and submits after a pause.
- Say “confirm” or “cancel” for a pending action, or “stop” to interrupt. Use the menu bar to stop listening, and Settings → Voice to turn off listening on launch.
- Window context defaults on for voice and text when permission is available. Manage it in **Settings → Voice**. Turning it off stops any window stream. Continuous streaming remains opt-in.
- The panel docks at the top center. Escape, the S mark or an outside click collapses it while listening continues.
- Opening Settings keeps listening active. Speech appears in the pill as you talk. Use the S menu to pause listening.

### Grant access

In Setup or Settings, choose **Grant** for the capability you want. If macOS opens System Settings, a floating guide follows that permission. When macOS confirms access, Slipstream returns to the same step. **Back** returns without changing your grant. If macOS asks to quit and reopen, Slipstream remembers the step for up to ten minutes.

- **Microphone** enables voice input. The orange microphone indicator belongs to macOS.
- **Screen & System Audio Recording** enables window capture. If macOS requests a relaunch, reopen the installed copy in Applications.
- **App control** uses **System & App Protection Override** on Macs with per-app permissions. Select Slipstream and allow the intended app. On older systems use **Privacy & Security → Accessibility**. A scoped grant may apply to just one app. Launching an app or opening a web search works without granting desktop control.

## Local models

Setup downloads **Qwen2.5 0.5B** for fast decisions (about 400 MB). The selected profile handles routing if the small model is missing or fails. It also plans actions and answers questions.

| Profile | Model | Approx. model disk | Minimum RAM (heuristic) |
| --- | --- | ---: | ---: |
| Essential | Qwen2.5 1.5B | 1 GB | 4 GB |
| Everyday | Qwen2.5-VL 3B | 3.2 GB | 8 GB |
| Advanced | Qwen2.5-VL 7B | 6 GB | 16 GB |

These are estimates. Setup recommends the 7B model only at 24 GB of RAM or above and defaults to Essential on Intel. All profiles use Whisper Base (148 MB). Model downloads need internet. Inference runs locally.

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
