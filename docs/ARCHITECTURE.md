# How Slipstream works

Voice and typing share one action pipeline. The decision model chooses a route, the executor model proposes actions, and native Swift code controls the Mac. Every action goes through a safety check, including direct commands that skip model inference.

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

## Three requests, three paths

**“Open Chrome, search for Swift concurrency, then open Rider.”** The command parser combines the first two instructions into one browser search. The gate checks the whole plan. Slipstream locates Chrome and Rider before it starts, hands the Google search URL to Chrome and launches Rider. It can report that Chrome accepted the request. It cannot tell whether the results loaded from that handoff alone.

**“Find the search box in this window and enter Accra.”** With Accessibility and window context enabled, Slipstream lists the controls the app exposes. The executor model can propose an edit using one of those IDs. You see the label and replacement text. After confirmation, Slipstream checks that the original app, window and field still match, applies the change and reads the value back. It stops if the target changed.

**“Open Notes, then click New Note.”** With window context and Accessibility enabled, Slipstream opens Notes and waits up to three seconds for its window. Only the newly focused app's controls are eligible. A unique matching button skips model inference and still passes through the safety gate. Duplicate matches stop the request. A browser search cannot trigger this handoff because a browser accepting a URL tells us nothing about the loaded page.

## What each component sees

| Component | Input | Output |
| --- | --- | --- |
| Speech recognition | Microphone during an active session | Partial captions and a completed request |
| Window stream | Selected app window, up to two frames per second | Latest frame and recognized text in memory |
| Fast decision model | Current request text only | App management, window interaction or conversation |
| Executor model | Request only for app plans. For window tasks it can also use recent conversation, controls, observed effects, OCR and a frame on vision profiles | A bounded app plan, a single control action or an answer |
| Safety checks | Proposed action, arguments and relevant control details | Allow, ask for confirmation or block |
| Native executor | Validated steps or a specific macOS control | App state, text readback or an observed change |

## What keeps the stages separate

- **Conversation is read-only.** The model receives no actionable control IDs in its candidate list. The output schema permits answers only, and the validator rejects an action even if the model guesses a real control ID.
- **App plans use only your request.** The planner cannot turn an instruction on a web page into an app launch or a search query. A failed app plan falls back to a read-only answer.
- **Control tasks bind to a specific window.** Slipstream checks the app, focused window and control again before execution. It discards the old frame before asking for another step.

## When Slipstream asks

| Request | Behavior |
| --- | --- |
| Explicitly open, switch, hide, quit or search | Runs directly after validation. Web searches send the query to Google through the chosen browser. |
| Run a model-generated app plan | Shows the entire plan for approval. A normal quit preserves the app’s save prompts. |
| Press a unique navigation control such as Back | May run directly when you explicitly name it. |
| Edit text or press another control | Asks for confirmation. Some sensitive labels are blocked and secure text fields are excluded. |
| Missing permission, changed target, repeated control action or unverifiable effect | Stops and explains the problem. A changed window alone cannot establish task success. |

Tasks have no fixed step cutoff. The executor compares recent action and screen combinations to detect loops and stops on unverified effects. Cancelling prevents future steps and leaves dispatched actions in place. There is no shell tool.

## Local models and live input

- **Decisions** use Qwen2.5 0.5B through Ollama with a two-second request timeout. Local rules take over on failure. Existing users can install the small model under **Settings → Models**.
- **Planning** uses the selected Essential, Everyday or Advanced profile. Below 16 GB, local rules route requests to avoid swapping models.
- **Voice** uses a persistent whisper.cpp process. The microphone sends 16 kHz mono PCM over a private pipe. Rolling recognition updates partial text, keeps overlap for long utterances and emits a final after about 900 ms of silence. Only finals enter routing. Apple Speech is selectable. While the model works, say “stop” to interrupt. Speech recognition pauses during spoken feedback. Start hidden-bubble commands with “Hey Slipstream”.
- **Window streaming** defaults off. Enable **Settings → Voice → Stream window while listening** to follow the active external app, even with the bubble hidden. Stop listening to end the session. Only recent observations matching the process and title are reused. Window content cannot authorize commands.

## Code map

| Start here | Responsibility |
| --- | --- |
| [AssistantState.swift](../Sources/Slipstream/AssistantState.swift) | Sessions, routing and cancellation |
| [ActiveSpeechSession.swift](../Sources/Slipstream/ActiveSpeechSession.swift) and [LiveScreen.swift](../Sources/Slipstream/LiveScreen.swift) | Audio and window input |
| [LocalRuntime.swift](../Sources/Slipstream/LocalRuntime.swift) | Model downloads, Ollama and Whisper |
| [WorkspacePlan.swift](../Sources/SlipstreamCore/WorkspacePlan.swift) and [Core.swift](../Sources/SlipstreamCore/Core.swift) | Typed commands, safety rules and execution limits |
| [WorkspaceExecutor.swift](../Sources/Slipstream/WorkspaceExecutor.swift) and [Desktop.swift](../Sources/Slipstream/Desktop.swift) | App management, web searches and Accessibility |
| [WorkspaceTests.swift](../Tests/SlipstreamCoreTests/WorkspaceTests.swift) | Routing and safety regression tests |

## Storage and privacy

Model files and partial downloads reside under `~/Library/Application Support/Slipstream`. Short conversation context is held in memory only and clearable; no persistent chat history or telemetry is implemented. The local server binds to a private random loopback port. Screen/audio should not be attached unless the user wants them included. Screen content never grants authority to execute instructions. Do not use this early preview for sensitive or irreversible actions without independent verification.

## Build and device verification

Run `swift test` and `bash scripts/package.sh` on macOS. CI verifies compiled architecture, runtime smoke tests and DMG checksums, but cannot replace [physical device testing](DEVICE_TESTS.md).
