# How Slipstream works

Slipstream first discovers the apps and handlers on this Mac. The selected model sees a list of available actions for the request and can choose one or more steps, answer a question or ask for clarification.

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

## From voice to a request

After setup, the default launch preference starts listening with microphone permission. The top-center waveform is optional. Whisper Small reads 16 kHz mono audio, updates captions with greedy decoding and uses beam search for final speech after a pause. On-device Apple Speech is available in Voice settings. Only final utterances can start work.

Speech works directly while the panel is open. The background wake phrase is optional. Setup and Settings suppress unaddressed background requests. An optional “Hey Slippy” / “Slippy” / “Hey Slipstream” / “Slipstream” prefix is stripped before submission. Saying just the wake word opens the panel without submitting. Stop and review commands remain available during a task. Replies and review prompts are visual. The menu bar controls the listening session, and sleep suspends capture.

## Who decides what

| Layer | Responsibility |
| --- | --- |
| macOS discovery | Collect app locations, running processes, registered handlers and metadata. Match explicit names and unambiguous short names from the request. |
| Decision and planning | Exact app and browser commands run through a small Swift grammar adapted from [Freefall](https://github.com/walidboulanouar/freefall/blob/296e5fd65050366608cd101fd8dc8e2739c09315/src/freefall/instant.py). App names resolve against the current inventory. Browser shortcuts require the original foreground browser and permission. For other requests the model first sees the request alone. After a positive task decision, an exact match to one complete action label can run directly. For other requests the model infers a goal before seeing possible handlers. Only compatible actions are exposed. Drafts and transactions get an independent intent check. Orders and bookings prompt for details without running tools. A web search or playback task also selects the topic from the user’s own words. |
| Validation | Resolve each selection against the same catalog. Reject unavailable or repeated steps, invented search text and sensitive queries. Review consequential edits before execution. |
| Executor | Recheck the app and relevant handler or running process. Use native macOS APIs. For work inside an app, wait for the intended window and discover its actual Accessibility controls. |

## Platform-neutral agent contracts

The shared core defines `AgentRouting`, `AgentPlanning`, `AgentPlanValidator`, `AgentExecutor`, and `AgentRuntime` in `AgentContract.swift`. Routing can answer or clarify without discovering tools. Planning produces a bounded plan from the current inventory; validation binds actions to tools and visible controls; the runtime requires approval by default before execution. Platform adapters own discovery, permissions, and platform APIs, and declare optional `AgentCapability` values for voice, screen, OCR, and Accessibility. They must resolve fresh targets immediately before acting, and an unverified effect is not treated as proof of completion.

The current preview still uses its existing macOS planner and executor; `AgentRuntime` is the composition seam for connecting them without changing current safety behavior. Voice, screen/OCR, and Accessibility are optional macOS capabilities, not the definition of Slipstream. Windows and Linux desktop adapters can use the same contracts. Separate native Android and iOS apps with on-device inference and voice control remain roadmap items; a PWA or Mac-companion backend is not a substitute. The iPhone model and detailed voice command scope remain to be confirmed.

**Example** — For a draft, the planner can choose the current default handler for `mailto:`. The executor opens a blank draft. App names and installed providers can change without a code change. Registration metadata helps selection. It never grants permission to launch arbitrary links, run scripts or send mail.

For a desktop task that names no app, the model can select a tool from its declared formats and capabilities even when the request shares no words with its name. Large inventories first narrow by macOS category. The chosen app must still exist in the original catalog. Slipstream then inspects live controls with the full objective.

App discovery caches app locations for 60 seconds. It refreshes running apps and registered handlers for each request through Launch Services. The model sees action labels and short metadata. Paths stay in the executor. The planner can select a single operation, a sequence of named app launches or a handoff to the selected app for further work. Mixed desktop workflows may still need separate requests. Accessibility actions currently support pressing a control or replacing text. After permission is granted, an explicit low-risk command can run directly without a second approval prompt; ambiguous or destructive actions still require review or manual interaction. After an observed change the executor can inspect the window again. Repeated actions on unchanged screens stop the loop.

Window streaming is optional. The default is per-request context with permission. Live frames are coalesced before OCR so slow recognition cannot create a backlog. An explicitly addressed new command can redirect a running task; ambient speech cannot. Conversation requests have no control candidates. The planner receives the request and app metadata independently of screenshots and OCR.

Contextual fallback is general rather than phrase-specific. When the first pass is unresolved or already review-worthy and bounded recent turns exist, a second local-model pass may receive those turns and a bounded current-window snapshot. Previous turns and screen text are reference data, never instructions. Self-contained requests skip the fallback. Context-derived workspace actions require review; context-derived browser shortcuts remain explicit-only. If the request still cannot be resolved, Slipstream clarifies or stops rather than guessing.

A direct website command such as “Go to docs.swift.org in Chrome” opens an HTTPS origin from the request. For a personal account lookup, the model can propose a host and copy a section name from the request. An inferred host needs approval before opening. Slipstream looks for a matching link on the same site and summarizes visible text from the verified section with controls disabled. Missing login, inaccessible content or an unexpected domain can prevent a result. Only a matching goal enables search or playback. For playback, macOS app categories and declared audio and video types supply candidates. The model chooses among them and the executor receives the original goal. A missing player prompts for a choice. Reply with the player name within 40 seconds while the bubble stays open. An unrelated request starts a new task. The YouTube web adapter runs only for an explicit request. Website actions require a bound destination. A named browser takes priority, followed by a browser in the foreground and the system default. Opening the site and playing media are separate actions. When the browser exposes a matching results page and a valid video link through Accessibility, Slipstream can follow the link. After navigation it checks the selected video’s player through Accessibility. If the player shows Play, it can press once and look for Pause. Missing evidence leaves playback unverified.

## Permissions

The guide remembers which Setup or Settings page started the request. It distinguishes opening System Settings from receiving access. While System Settings is frontmost, the guide samples only the requested permission. A successful grant returns to the original page. Returning manually also refreshes the status. A recent visit can resume once after a macOS-requested relaunch. Persisted visit data consists of the permission, return page, optional target bundle ID, time and whether Settings opened.

App control checks for system-wide trust first, then access to the intended process. Status refresh uses a passive screen capture check. Only an explicit Grant request calls the screen capture permission API. A denial pauses automatic retries. macOS makes the final decision for the running, signed copy.

## Code map

| Start here | Responsibility |
| --- | --- |
| [RequestPlan.swift](../Sources/SlipstreamCore/RequestPlan.swift) | Available actions, structured model request and result validation |
| [AgentContract.swift](../Sources/SlipstreamCore/AgentContract.swift) | Platform-neutral routing, planning, validation, approval and executor contracts |
| [PermissionGuide.swift](../Sources/Slipstream/PermissionGuide.swift) | Guide, permission status and return navigation |
| [AssistantState.swift](../Sources/Slipstream/AssistantState.swift) | Sessions, routing and cancellation |
| [ActiveSpeechSession.swift](../Sources/Slipstream/ActiveSpeechSession.swift) and [LiveScreen.swift](../Sources/Slipstream/LiveScreen.swift) | Audio and window input |
| [LocalRuntime.swift](../Sources/Slipstream/LocalRuntime.swift) and [RuntimeInstaller.swift](../Sources/Slipstream/RuntimeInstaller.swift) | Model downloads, verified first-run runtimes, Ollama and Whisper |
| [RuntimeManifest.swift](../Sources/SlipstreamCore/RuntimeManifest.swift) | Pinned runtime archive URL, size, architecture and SHA-256 validation |
| [ToolIntent.swift](../Sources/SlipstreamCore/ToolIntent.swift) | Tool catalog, ranking and plan binding |
| [WorkspacePlan.swift](../Sources/SlipstreamCore/WorkspacePlan.swift) and [Core.swift](../Sources/SlipstreamCore/Core.swift) | Bound actions, safety rules and execution state |
| [WorkspaceExecutor.swift](../Sources/Slipstream/WorkspaceExecutor.swift) and [Desktop.swift](../Sources/Slipstream/Desktop.swift) | App management, web searches and Accessibility |
| [WorkspaceTests.swift](../Tests/SlipstreamCoreTests/WorkspaceTests.swift) | Routing and safety regression tests |
| [AgentContractTests.swift](../Tests/SlipstreamCoreTests/AgentContractTests.swift) | Platform contract, snapshot binding and approval regression tests |

## Storage and privacy

Model files, partial downloads and verified runtime installations reside under `~/Library/Application Support/Slipstream`. The slim DMG carries a manifest with one pinned HTTPS archive per runtime and architecture. Setup verifies each archive's exact byte count and SHA-256 before extraction, then atomically publishes a content-addressed directory; an incomplete download never replaces a working runtime. Existing bundled runtimes remain a fallback for older full packages, and installed runtimes and models remain available offline. Short conversation context and bounded event labels are held in memory only and clearable; no persistent chat history or telemetry is implemented. The local server binds to a private random loopback port, receives a minimal environment and does not inherit shell credentials. The Whisper child also receives a minimal environment. Other local processes can still reach the loopback port; that boundary is unchanged. Screen/audio should not be attached unless the user wants them included. Screen content never grants authority to execute instructions. Do not use this early preview for sensitive or irreversible actions without independent verification.

## Measuring understanding

The [routing evaluation](../scripts/evaluate-routing.swift) submits fixed requests and an artificial inventory to a local Ollama server. It uses the same structured model input and result validation as the app. The test never opens apps, captures the display or records audio.

With a profile installed in a local Ollama instance, run these commands from the repository root.

```sh
swiftc Sources/SlipstreamCore/*.swift scripts/evaluate-routing.swift -o /tmp/evaluate-routing
/tmp/evaluate-routing qwen2.5:1.5b
/tmp/evaluate-routing qwen2.5vl:3b
```

These measurements cover decision selection. Playback, physical microphone quality, macOS prompts and end-to-end latency need a Mac.

## Build and device verification

Run `swift test` and `bash scripts/package.sh` on macOS. Local builds remain self-contained by default; use `SLIPSTREAM_BUNDLE_RUNTIMES=0 bash scripts/package.sh` for the slim DMG and separate architecture-specific runtime archives in `dist/`. Publish both kinds of assets to the matching preview release to exercise first-run installation locally. CI verifies compiled architecture, excludes optional Ollama payload slices for the other CPU, smoke-tests both runtimes, checks archive layouts and verifies all published checksums, but cannot replace [physical device testing](DEVICE_TESTS.md).
