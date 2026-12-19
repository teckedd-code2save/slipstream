# Slipstream

A minimal, local-first macOS assistant with three native surfaces: a glass floating bubble, first-run local model setup, and settings. SwiftUI + AppKit; no Electron.

## Install
Get the appropriate DMG from [Releases](https://github.com/teckedd-code2save/slipstream/releases). macOS 14+; Apple Silicon recommended, Intel CPU inference supported in principle. Development DMGs are ad-hoc signed, not Developer ID signed or notarized. Only install builds you trust; do not disable Gatekeeper. Apple Developer credentials are needed for notarized distribution.

Drag Slipstream into Applications. Open it, choose a hardware-appropriate model profile, download and verify it, then grant optional permissions. The menu bar S mark opens the assistant or settings. Default shortcut: Option–Space (Control–Space alternative).

## Using the assistant
- Type and press Return, or record with the microphone and tap again to transcribe locally. Review the transcript before submitting.
- The window icon explicitly attaches the previous application's front window. ScreenCaptureKit + Apple Vision OCR provide context; multimodal profiles also send a window image to the bundled loopback runtime.
- The local model can propose a press on a labeled accessibility element or replacement text. You must confirm each action. Slipstream checks the target window, label, permissions and action type again before executing. Text is checked afterward; a successful press means macOS accepted the action, not that the intended application outcome was verified.
- Stop from the bubble or menu bar. No shell, arbitrary coordinates, passwords or autonomous multi-step execution. No background microphone or screen capture.

## Local model profiles
| Profile | Model | Approx. model disk | Minimum RAM (heuristic) |
|---|---|---:|---:|
| Essential | Qwen2.5 1.5B | 1 GB | 4 GB |
| Everyday | Qwen2.5-VL 3B | 3.2 GB | 8 GB |
| Advanced | Qwen2.5-VL 7B | 6 GB | 16 GB |

These are estimates, not benchmark results. Setup uses actual physical memory and free disk space, recommending the 7B profile only at 24 GB or higher. Intel defaults to Essential. All profiles use Whisper Base (148 MB, pinned SHA-256), and macOS system voices for optional speech synthesis. Ollama pulls its verified model blobs, and retries reuse existing downloads. Whisper retries retain partial files, verify the full pinned hash, and move atomically into place. A real generation check is required before setup completes. The app does not need a cloud account; cloud inference is **not implemented**.

Weights and runtime data live in ~/Library/Application Support/Slipstream. No prompt history is persisted by the application. Local server binds to a private randomly selected loopback port, not a public interface. Model download contact with the registry and Hugging Face is required once. Avoid attaching confidential windows: another local process with machine access is outside the threat model.

## Build and CI
GitHub Actions compiles and tests on separate Intel and ARM macOS runners, packages the bundled Ollama and whisper.cpp engines, validates architecture and disk image, and publishes a prerelease with SHA-256 checksums after both jobs succeed. No local Xcode needed for installation. To develop on macOS with Xcode command-line tools and CMake:
```sh
swift test
bash scripts/package.sh
```
The package script downloads a pinned Ollama archive and builds whisper.cpp at v1.8.3. It requires network access. Core model/action tests run before packaging.

## Project status
Early development, not a production-validated autonomous agent. See [device acceptance checklist](docs/DEVICE_TESTS.md). The UI is implemented from approved Slipstream mockups with native blur and an original flowing S vector; system appearance and wallpaper affect glass rendering. App and model capability claims must be validated on physical machines. Cloud providers, model benchmarking beyond health checks, arbitrary model imports, streaming speech and multi-step execution are future scope.

## Licenses
Application MIT. Ollama and whisper.cpp are separate MIT projects; runtime license files are bundled. Model weights have separate terms: inspect the exact [Qwen2.5](https://ollama.com/library/qwen2.5) / [Qwen2.5-VL](https://ollama.com/library/qwen2.5vl) and [Whisper](https://huggingface.co/ggerganov/whisper.cpp) licenses before redistribution. No model weights are included in the DMG.

### Fast paths and live perception

The bubble can be opened from the menu or shortcut even while models are not yet installed.
Typed commands such as `open Safari`, `open Calculator`, `press "Search"`, and
`replace text in "Search" with "hello"` use native routes, without model inference.
Control commands require front-window context, Accessibility, a unique exact label, and
confirmation. Other requests use the selected local model through a typed decision-provider
interface. A future dedicated candidate-scoring model can implement that interface; it is not
bundled yet.

On supported Macs and languages, Apple Speech streams partial transcripts with
`requiresOnDeviceRecognition` enabled; permission is optional. If unavailable before recording,
Slipstream uses the installed local Whisper model (transcription after recording). No cloud
speech fallback is used. All transcripts remain reviewable before submitting.

While an action awaits approval, Slipstream samples the selected accessibility control for
invalidation; before execution it collects a fresh target list. After a press it samples AX
state for up to 1.5 seconds; a changed window is evidence of change, not proof of task success.
Text replacement is checked by readback. Model-driven tasks may propose up to four individual
confirmed actions, stop on repeated actions or unobserved effects, and retain step evidence
only in memory. With front-window context and screen permission, ScreenCaptureKit streams the unambiguously selected window at up to two frames per second during an active model task. OCR runs off the UI thread and only the latest frame and text are retained. Decisions consume a fresh observation when available, otherwise a one-shot screenshot. Capture stops at task end/cancellation. Continuous semantic reasoning over frames and local Whisper streaming remain future work.

### Updating
Quit Slipstream and replace the application bundle in Applications. Keep
`~/Library/Application Support/Slipstream`: model weights and partial downloads
are stored there, not inside the app. Setup checks the existing local model
inventory before pulling anything and reuses installed weights. macOS may
require privacy permissions again when an ad-hoc signed build changes.
For computer control grant Privacy & Security → Accessibility; System & App
Protection Override is not needed.
