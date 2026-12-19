# Physical Mac acceptance checklist
Run separately on Apple Silicon and Intel (macOS 14+).
- Verify DMG architecture and checksum, install, launch, check icon and menu visibility.
- Compare three native surfaces to approved reference: glass transparency, S mark, colors, hierarchy, no permanent dashboard. Test light/dark and reduced motion, multiple displays, external keyboard.
- Verify the default hotkey; change shortcut, test menu fallback. Test launch-at-login and quit.
- Confirm real detected RAM, architecture, disk capacity. Disconnect network during a model download, restart and resume. Verify checksum failure and insufficient disk errors. Install and run the selected model, then disconnect networking and run text/vision.
- Deny microphone and screen permissions, ensure errors are honest. Grant microphone, record speech, transcribe, cancel and check temporary audio is removed.
- Open a benign app like TextEdit. Enable screen context and ask what is visible; check OCR/vision against the actual window. Test permission revocation.
- Use a benign labeled text field or button, review proposed action and cancel. Repeat and confirm. Change the target/window before confirming: stale action must fail. Test secure fields do not become targets.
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
