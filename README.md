<div align="center">

<img src="docs/assets/mark.svg" width="80" alt="Slipstream">

# Slipstream

**Your computer. Your models. Your assistant.**

A native, open-source, local-first AI assistant that understands your voice and your active window and helps you act — with your permission and clear intent.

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
- **Voice** starts after setup with microphone permission. Whisper transcribes speech locally and replies appear as text. Voice settings let you hide the waveform or require a wake phrase in the background.
- **Live screen context:** opt-in window capture, incremental OCR and optional multimodal reasoning.
- **App discovery** lets the local planner select installed apps using registered handlers, document formats, app categories and running state.
- **Execution** checks the proposed actions against the current inventory and verifies live Accessibility targets before acting.
- **Platform adapters:** the current preview uses SwiftUI and AppKit on macOS, with builds for Apple Silicon and Intel. Shared routing, planning, safety, and execution contracts are platform-neutral.

Slipstream is an **early developer preview**, not a production-validated autonomous computer agent. Its direction is a general local-first desktop computer agent, not only a macOS voice and window assistant. The current design is intentionally small: a floating bubble, guided setup, and settings. Separate native Android and iOS apps with on-device inference remain planned; this preview does not include those apps.

## Architecture

Spoken and typed requests use the same pipeline. Slipstream discovers available apps and controls, then the selected local model chooses actions from that inventory. A model-generated phrase cannot become an application path.

```mermaid
flowchart TD
    A[Voice or text] --> B[Discover apps and capabilities]
    B --> Q{User asks for action?}
    Q -->|No| D[Show reply]
    Q -->|Yes| C{Choose available action}
    C -->|Answer or clarify| D
    C -->|App tasks| E[Validate actions and targets]
    C -->|Current window| F[Inspect live controls]
    F --> E
    E -->|Allowed| G[Run through platform adapter]
    E -->|Needs review| H[Ask for approval]
    H -->|Approved| G
    E -->|Blocked| D
    G -->|More UI work| F
    G -->|Done| D
```

The shared core now defines `AgentRouting`, `AgentPlanning`, `AgentPlanValidator`, `AgentExecutor`, and `AgentRuntime`. These contracts keep model proposals separate from platform permissions and execution. The current macOS planner and executor remain the preview implementation; connecting them to this seam is tracked in the roadmap.

**“Hey Slippy, play me a Swift tutorial.”**

The planner keeps “play me a Swift tutorial” as the objective when choosing among installed media apps and inspecting live controls. If no player fits, name one in the next reply. Naming YouTube explicitly enables its web player adapter.

[How the models and safety checks work](docs/ARCHITECTURE.md) · [Test on a Mac](docs/DEVICE_TESTS.md) · [Roadmap](ROADMAP.md)

## Get started

1. Choose Apple Silicon or Intel on the [download page](https://slipstream-dun.vercel.app/#downloads). The [release list](https://github.com/teckedd-code2save/slipstream/releases) includes both DMGs and their checksums. Match the revision in the filename to the S menu after launch.
2. Move Slipstream to Applications and open it. Requires macOS 14 or later.
3. Choose the recommended local model. First setup downloads and verifies the Mac-specific local runtimes and model, then you can grant only the permissions you want.
4. Use **Option + Space**, the menu bar item, or simply speak while listening — no wake word is required.

GitHub previews use ad-hoc signatures. macOS may ask for permissions again after an update. For local testing, reuse a signing identity with the [signing guide](docs/SIGNING.md). Public releases need Developer ID signing and notarization.

### Updating

Choose **Quit Slipstream** from the menu bar. Replace the copy in Applications, eject the disk image, then launch Slipstream from Applications. Starting in 0.2.0, compare the build ID under the S menu with the DMG filename. **Keep `~/Library/Application Support/Slipstream`** — model weights, verified local runtimes and partial downloads are outside the app bundle. Setup detects existing models and verifies them rather than downloading them again. The slim DMG downloads its architecture-specific Ollama and Whisper runtime archives once during setup, checks their byte counts and SHA-256 digests, and reuses them on later launches. Once the runtimes and selected model are installed, inference works offline. Older copies with bundled runtimes continue to use those runtimes. macOS may request permissions again after updating.

## Example requests and intended outcomes

| Request | Path |
| --- | --- |
| `I need to send a mail` | Request a blank draft in the default mail app. Nothing is sent. |
| `Go to docs.swift.org in Chrome` | Open the named HTTPS site in a registered browser. |
| `Next tab` or `Scroll down` | Navigate the focused browser. |
| `Open Rider` | Launch JetBrains Rider if that short name identifies one installation. |
| `Play me a Swift tutorial` | Select an installed player based on its declared capabilities. |
| `Open Notes then open Rider` | Launch both apps in the order requested. |
| `How do I quit Chrome?` | Answer without quitting the browser. |
| `open Notes, then click New Note` | Wait for Notes, check its controls and ask before clicking. Requires window context and Accessibility. |
| `switch to VS Code` | Activate a running editor |
| `quit Xcode` | Request a normal quit directly |
| `hide Slack` | Hide a running app |
| `press "Search"` | Press a named live Accessibility target when permission is granted |
| `replace text in "Search" with "hello"` | Replace text in a named target when the exact text is explicit |
| Ask about your front window | Opt-in screen context and local inference |

Direct website commands use the domain you said or typed. The decision model classifies other requests before choosing a browser action. Orders and reservations prompt for details. Slipstream cannot complete purchases. Exact commands such as “Open Chrome”, “Next tab” and “Scroll down” skip model inference. Browser shortcuts require app control and a focused browser. Web searches send the requested terms to Google. Explicit YouTube playback uses a browser. Slipstream prefers a named browser, then the foreground browser, then your default browser. A search handoff does not verify the loaded results. To stream the active window during a voice session, enable **Settings → Voice → Stream window while listening**. The stream follows focus even when the bubble is hidden. Stop listening to end it.

### Voice and window controls

- Listening defaults on after setup with microphone permission. Speak directly when the panel is open. In Settings → Voice you can hide the waveform or require a wake phrase in the background. Nearby speech can trigger actions when the wake phrase is optional. If you say **“Hey Slippy”**, **“Slippy”**, **“Hey Slipstream”** or **“Slipstream”**, it is stripped before the request is handled. Speech submits after a pause and the panel opens to show the request and reply.
- Say “confirm” or “cancel” for a pending action, or “stop” to interrupt. Use the menu bar to stop listening, and Settings → Voice to turn off listening on launch. macOS shows its own orange microphone indicator while any app is using the mic.
- Window context defaults on for voice and text when permission is available. Manage it in **Settings → Voice**. Turning it off stops any window stream. Continuous streaming remains opt-in.
- The panel docks at the top center. Escape, the S mark or an outside click collapses it while listening continues.
- Setup and Settings suppress unaddressed background requests. Speech appears in the pill as you talk. Use the S menu to pause listening.

### Grant access

In Setup or Settings, choose **Grant** for the capability you want. If macOS opens System Settings, a floating guide follows that permission. When macOS confirms access, Slipstream returns to the same step. **Back** returns without changing your grant. If macOS asks to quit and reopen, Slipstream remembers the step for up to ten minutes.

- **Microphone** enables voice input. The orange microphone indicator belongs to macOS.
- **Screen & System Audio Recording** enables window capture. If macOS requests a relaunch, reopen the installed copy in Applications.
- **App control** uses **System & App Protection Override** on Macs with per-app permissions. Select Slipstream and allow the intended app. On older systems use **Privacy & Security → Accessibility**. A scoped grant may apply to just one app. Launching an app or opening a web search works without granting desktop control.

## Local models

Your selected profile handles interpretation, planning and replies. Earlier installations may still have the old 0.5B model on disk. You can remove it in Settings → Models.

| Profile | Model | Approx. model disk | Minimum RAM (heuristic) |
| --- | --- | ---: | ---: |
| Essential | Qwen2.5 1.5B | 1 GB | 4 GB |
| Everyday | Qwen2.5-VL 3B | 3.2 GB | 8 GB |
| Advanced | Qwen2.5-VL 7B | 6 GB | 16 GB |

These are estimates. Setup recommends the 7B model only at 24 GB of RAM or above and defaults to Essential on Intel. All profiles use Whisper Small (466 MiB). First setup also downloads the app's local runtime archives; runtime and model downloads need internet. Inference runs locally and installed runtimes and models can be reused offline.

## Build from source

On macOS with Xcode Command Line Tools and CMake:

```sh
git clone https://github.com/teckedd-code2save/slipstream.git
cd slipstream
swift test
bash scripts/package.sh
```

The package script downloads a pinned Ollama archive, builds whisper.cpp from a verified commit, and creates architecture-specific runtime archives. Local builds remain self-contained by default; set `SLIPSTREAM_BUNDLE_RUNTIMES=0` for a slim local DMG. GitHub Actions and releases default to the slim variant. The DMG and runtime archives are written to `dist/`; slim first-run downloads require publishing those archives to the matching preview release (GitHub Actions does this automatically). Network access is required for packaging and first-run runtime/model downloads. `swift test` requires a full Xcode installation because Command Line Tools alone do not include XCTest. GitHub Actions builds and tests separate Intel and Apple Silicon packages and publishes checksum-verified prereleases. See [contributing](CONTRIBUTING.md) for development workflow.

## Contributing

Contributions are welcome across Swift/macOS engineering, local inference, audio and vision, accessibility, evaluation, documentation and device testing. Start with the [roadmap](ROADMAP.md), open an [issue](https://github.com/teckedd-code2save/slipstream/issues), or read [CONTRIBUTING.md](CONTRIBUTING.md).

Report suspected vulnerabilities privately using [SECURITY.md](SECURITY.md). Keep private prompts, screenshots and credentials out of public reports.

## License

Slipstream is [MIT licensed](LICENSE). Ollama and whisper.cpp are separate MIT projects; bundled runtime license files are provided. Downloaded weights have their own terms: [Qwen2.5](https://ollama.com/library/qwen2.5), [Qwen2.5-VL](https://ollama.com/library/qwen2.5vl), and [Whisper](https://huggingface.co/ggerganov/whisper.cpp). Check the exact model license before redistribution.
