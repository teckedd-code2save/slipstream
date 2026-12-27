# Physical Mac acceptance checklist
Run separately on Apple Silicon and Intel (macOS 14+).
- Verify DMG architecture and checksum, install, launch, check icon and menu visibility.
- Compare three native surfaces to approved reference: glass transparency, S mark, colors, hierarchy, no permanent dashboard. Test light/dark and reduced motion, multiple displays, external keyboard.
- Verify the default hotkey; change shortcut, test menu fallback. Test launch-at-login and quit.
- Confirm real detected RAM, architecture, disk capacity. On a slim DMG, disconnect network during a first-run runtime download, restart and resume; verify size/checksum failure leaves the prior runtime untouched. Install and run the selected model, then disconnect networking and run text/vision. Also disconnect during a model download, restart and resume, and verify checksum failure and insufficient disk errors.
- Deny microphone and screen permissions, ensure errors are honest. Grant microphone, start a listening session, speak and pause: partial captions should appear and the utterance should auto-submit without clicking. Verify silent replies, automatic resumption, wake phrase with the bubble hidden, stop from the menu, permission revocation, sleep/lock interruption, and the absence of audio files. Repeat with on-device Apple Speech unavailable and Whisper installed.
- Open a benign app like TextEdit. Enable screen context and ask what is visible; check OCR/vision against the actual window. Test permission revocation.
- Use a benign labeled text field or button. Verify an explicit low-risk command runs without a second prompt, while an ambiguous proposal still requires review. Test cancel and confirm on that ambiguous path. Change the target/window before confirming: stale action must fail. Test secure fields do not become targets.
- Interrupt a text task, record/transcribe, or stop during install; no late UI response or computer action should occur.
- Verify model process exits on quit. Check memory and latency under normal use; measure Intel CPU performance independently.
- Confirm no model request is sent outside loopback, and only the pinned runtime/model downloads make intended external requests.

## Window interaction regression (physical Mac)
- After setup, verify the top-center waveform follows speech. Hide it in Settings → Voice and verify a spoken request still opens the panel after you leave Settings.
- Speak softly and loudly. Check that the waveform follows the input in the open panel, settles on silence and respects Reduce Motion. Verify placement after switching displays.
- Escape, the S mark and repeated hotkey dismiss the bubble; clicking any other app or switching apps dismisses it without swallowing the click.
- Open Settings or Setup while the bubble is visible: the bubble disappears, settings controls and tabs respond, and closing/minimizing does not resurrect it.
- Open and dismiss expanded responses; check no large invisible panel intercepts clicks beneath the glass.
- Click inside the expanded panel to type or confirm. Check that no microphone playback or stop buttons appear and that replies stay silent.

## Permission handoff

- From Setup → Permissions, open Microphone settings. Confirm the guide appears without taking focus. Choose Back without granting and verify the same step is selected and access remains off.
- Grant Microphone from Settings → Privacy. Check for a green acknowledgement, automatic return to Privacy and live input when listening on launch is enabled. Opening General must keep the waveform active.
- Grant Screen & System Audio Recording. If macOS requests a relaunch, verify the same step appears once on reopening. Capture a window and compare the result to the permission row.
- On a Mac with per-app grants, allow one target and leave a second unapproved. Confirm the status follows the intended app and the unapproved one receives no interaction. Grant control of all apps and repeat with both targets. Repeat on an older Mac using global Accessibility. Leaving Settings open must never trigger repeated recording sheets.
- Switch to another app during a grant. Verify the guide yields focus. Return to System Settings and finish the grant. Repeat with a previously installed ad-hoc copy replaced in Applications.

## Voice, routing and workspace actions

- Say “Hey Slippy, open Rider” with Rider installed. Check it launches without manual review. Ask “Play me a YouTube video” with and without browser control and verify the actual browser destination. Check playback with autoplay off and on. Switch tabs mid-request and verify the assistant never presses Play in an unrelated tab. Try “Next tab” in a browser, then try “Reload” in a code editor and verify no browser shortcut is sent. Ask “Order me something to eat” and verify no browser, YouTube or unrelated action runs.

- Run the same requests using Essential, Everyday and Advanced, where supported. Confirm that removing a legacy 0.5B model has no effect and inference stays on loopback.
- Try “What’s going on?”, “Don’t open Chrome” and “How do I quit Chrome?” with Mail and a browser registered. Verify no desktop or web actions run. With the wake phrase required, collapse the panel and check that conversation is ignored.
- With Chrome in front and a different browser set as default, request a song, a Swift tutorial and an explicit search. Check the chosen player, then request a video on YouTube. Verify the search terms exclude the selected service. Check a blocked autoplay and an inaccessible results page separately.
- With all-apps control already enabled, verify both Finder and another app. Reopen Slipstream Settings while screen permission is denied. Switching tabs and returning should never open another system prompt.
- Turn live window streaming on, start listening, switch between two apps and dismiss the bubble. Verify the indicator, correct context, ambiguous-window fallback and teardown on sleep, permission revocation and stop.
- Say “Open Chrome, search for Swift concurrency, then open Rider”. Confirm the search is dispatched once and the editor opens. Try a missing app and check no steps run before app resolution finishes.
- Quit a named browser, then try an ambiguous quit request. Check that ambiguous targets require review and unsaved work gets the normal save dialog.
- During model inference say “stop”. Verify delayed model responses never execute and a fresh request still works.
- Check a unique Back button, duplicate Back controls, sensitive fields, model-generated plans, app switching during a pending edit and cancellation from the menu.
- With window context attached, say “Open Notes, then click New Note”. Switch away before Notes gains focus. Confirm that the second step cannot land in another app. Repeat without changing focus and verify the explicit command behavior; an ambiguous action must still require confirmation.
- Ask “How do I click Send?” while a real Send button is visible. Confirm the request produces only an answer.

- Launch with microphone permission undecided and verify the first request. Relaunch with access granted. Try “Hey Slippy”, pause, then speak a command. Try “Hey Slipstream, open Calendar” in one breath. Turn on the background wake phrase requirement and check that unaddressed speech is ignored. Turn it off, close Settings and repeat with a direct request. Repeat after sleep and wake, with the startup toggle off and with permission denied.

- Change the default mail client and ask for a draft again. Verify the new client receives a blank draft. Install a new editor and try its name and supported document type without restarting Slipstream.
- For a notarized DMG, validate the stapled ticket and test a downloaded copy on another Mac. Check updates signed with the same Developer ID.
