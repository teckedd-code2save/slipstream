# Physical Mac acceptance checklist
Run separately on Apple Silicon and Intel (macOS 14+).
- Verify DMG architecture and checksum, install, launch, check icon and menu visibility.
- Compare three native surfaces to approved reference: glass transparency, S mark, colors, hierarchy, no permanent dashboard. Test light/dark and reduced motion, multiple displays, external keyboard.
- Verify the default hotkey; change shortcut, test menu fallback. Test launch-at-login and quit.
- Confirm real detected RAM, architecture, disk capacity. Disconnect network during a model download, restart and resume. Verify checksum failure and insufficient disk errors. Install and run the selected model, then disconnect networking and run text/vision.
- Deny microphone and screen permissions, ensure errors are honest. Grant microphone, start a listening session, speak and pause: partial captions should appear and the utterance should auto-submit without clicking. Verify speech output, automatic resumption, wake phrase with the bubble hidden, stop from the menu, permission revocation, sleep/lock interruption, and the absence of audio files. Repeat with on-device Apple Speech unavailable and Whisper installed.
- Open a benign app like TextEdit. Enable screen context and ask what is visible; check OCR/vision against the actual window. Test permission revocation.
- Use a benign labeled text field or button, review the proposed action and say cancel. Repeat and say confirm. Also test button-based confirmation. Change the target/window before confirming: stale action must fail. Test secure fields do not become targets.
- Interrupt a text task, record/transcribe, or stop during install; no late UI response or computer action should occur.
- Verify model process exits on quit. Check memory and latency under normal use; measure Intel CPU performance independently.
- Confirm no model request is sent outside loopback, and model downloads are the only intended external requests.

## Window interaction regression (physical Mac)
- Starting an already-configured app leaves only the menu bar item; shortcut or menu opens the bubble.
- Drag the flowing S logo and verify the bubble moves without changing input focus elsewhere.
- Escape, the close button and repeated hotkey dismiss the bubble; clicking any other app or switching apps dismisses it without swallowing the click.
- Open Settings or Setup while the bubble is visible: the bubble disappears, settings controls and tabs respond, and closing/minimizing does not resurrect it.
- Open and dismiss expanded responses; check no large invisible panel intercepts clicks beneath the glass.
- Verify clicking within the bubble (typing, microphone, confirm) does not trigger outside-dismissal, and dismissing an active task cancels pending actions/perception.

## Voice, routing and workspace actions

- Install the fast decision model in Models. Test with and without it and check no network requests are made for inference.
- Turn live window streaming on, start listening, switch between two apps and dismiss the bubble. Verify the indicator, correct context, ambiguous-window fallback and teardown on sleep, permission revocation and stop.
- Say “Open Chrome, search for Swift concurrency, then open Rider”. Confirm the search is dispatched once and the editor opens. Try a missing app and check no steps run before app resolution finishes.
- Test switching, hiding and quitting an IDE with unsaved work. Confirm that direct quits do not ask again and inferred plans require approval. Verify the normal save dialog, no forced exit and no continuation while quit is unverified.
- During model inference say “stop”. Verify delayed model responses never execute and a fresh request still works.
- Check a unique Back button, duplicate Back controls, sensitive fields, model-generated plans, app switching during a pending edit and cancellation from the menu.
- With window context attached, say “Open Notes, then click New Note”. Switch away before Notes gains focus. Confirm that the second step cannot land in another app. Repeat without changing focus and verify the confirmation.
- Ask “How do I click Send?” while a real Send button is visible. Confirm the request produces only an answer.

- Launch with setup finished and microphone access granted. Verify the microphone indicator appears without a bubble. Speak an unaddressed command, then “Hey Slippy, open Chrome”. Only the addressed command should run. Repeat with the startup toggle off and with microphone permission denied. Verify manual stop persists until restart and that sleep ends capture.
