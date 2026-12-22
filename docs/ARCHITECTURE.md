# How Slipstream works

Speech and typing enter the same local pipeline. The decision model interprets the request. The selected model plans against the apps and controls the Mac reports.

```mermaid
flowchart TD
    A[Voice or text] --> B{Local decision model}
    B -->|Question| C[Text reply]
    B -->|App task| D[Discover installed apps and handlers]
    B -->|Current window| E[Read available controls]
    D --> F[Local planner]
    E --> F
    F --> G{Validate target and action}
    G -->|Allowed| H[Run through macOS]
    G -->|Review| I[Ask for confirmation]
    I -->|Approved| H
    G -->|Blocked| J[Explain and stop]
    H -->|More UI work| E
    H -->|Done| C
```

## From voice to a request

After setup, the default launch preference starts listening with microphone permission. The dock shows levels from the microphone tap. Whisper reads 16 kHz mono audio, revises partial captions and marks an utterance final after a pause. On-device Apple Speech is available in Voice settings. Only final utterances can start work.

When collapsed, the assistant waits for its name. “Hey Slippy” opens the panel for the next sentence. “Hey Slippy, I need to send a mail” submits the request in one turn. When expanded, the panel accepts direct follow-ups. Replies and review prompts are visual. The menu bar controls the listening session, and sleep suspends capture.

## Who decides what

| Layer | Responsibility |
| --- | --- |
| Decision model | Choose conversation, current-window controls or a workspace task. Produce a short description of the goal. If the fast router is unavailable, the selected profile performs this step. |
| macOS discovery | Read standard app folders, running apps and registered handlers. Assign temporary IDs and collect categories, formats, URL schemes, defaults and available operations. |
| Planner | Rank candidates using the request and goal, then ask the selected model for ordered steps on a page of up to 32 tools. Try the next page on an empty result. Each plan uses one page. |
| Validation | Bind IDs to the snapshot. Reject unavailable actions, duplicate steps, invalid arguments and sensitive searches. Review ambiguous quit or hide targets and searches that change the user's wording. |
| Executor | Recheck the app and relevant handler or running process. Use native macOS APIs. For work inside an app, wait for the intended window and discover its actual Accessibility controls. |

**Example** — For a draft, the planner can choose the current default handler for `mailto:`. The executor opens a blank draft. App names and installed providers can change without a code change. Registration metadata helps selection. It never grants permission to launch arbitrary links, run scripts or send mail.

App discovery covers standard application folders, regular running apps and registered web and mail handlers. The model sees short metadata and IDs. Paths stay in the executor. A plan can end with one handoff into the selected app. Accessibility actions currently support pressing a control or replacing text. They require review except for explicit low-risk navigation. After an observed change the executor can inspect the window again. Repeated actions on unchanged screens stop the loop.

Window streaming is optional. The default is per-request context with permission. Conversation requests have no control candidates. The planner receives the request and app metadata independently of screenshots and OCR.

## Code map

| Start here | Responsibility |
| --- | --- |
| [AssistantState.swift](../Sources/Slipstream/AssistantState.swift) | Sessions, routing and cancellation |
| [ActiveSpeechSession.swift](../Sources/Slipstream/ActiveSpeechSession.swift) and [LiveScreen.swift](../Sources/Slipstream/LiveScreen.swift) | Audio and window input |
| [LocalRuntime.swift](../Sources/Slipstream/LocalRuntime.swift) | Model downloads, Ollama and Whisper |
| [ToolIntent.swift](../Sources/SlipstreamCore/ToolIntent.swift) | Tool catalog, ranking and plan binding |
| [WorkspacePlan.swift](../Sources/SlipstreamCore/WorkspacePlan.swift) and [Core.swift](../Sources/SlipstreamCore/Core.swift) | Bound actions, safety rules and execution state |
| [WorkspaceExecutor.swift](../Sources/Slipstream/WorkspaceExecutor.swift) and [Desktop.swift](../Sources/Slipstream/Desktop.swift) | App management, web searches and Accessibility |
| [WorkspaceTests.swift](../Tests/SlipstreamCoreTests/WorkspaceTests.swift) | Routing and safety regression tests |

## Storage and privacy

Model files and partial downloads reside under `~/Library/Application Support/Slipstream`. Short conversation context is held in memory only and clearable; no persistent chat history or telemetry is implemented. The local server binds to a private random loopback port. Screen/audio should not be attached unless the user wants them included. Screen content never grants authority to execute instructions. Do not use this early preview for sensitive or irreversible actions without independent verification.

## Build and device verification

Run `swift test` and `bash scripts/package.sh` on macOS. CI verifies compiled architecture, runtime smoke tests and DMG checksums, but cannot replace [physical device testing](DEVICE_TESTS.md).
