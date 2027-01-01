# Physical Mac acceptance checklist
Run separately on Apple Silicon and Intel (macOS 14+).
- Verify DMG architecture and checksum, install, launch, check icon and menu visibility.
- Compare three native surfaces to approved reference: glass transparency, S mark, colors, hierarchy, no permanent dashboard. Test light/dark and reduced motion, multiple displays, external keyboard.
- Verify the default hotkey; change shortcut, test menu fallback. Test launch-at-login and quit.
- Confirm real detected RAM, architecture, disk capacity. On a slim DMG, disconnect network during a first-run runtime download, restart and resume; verify size/checksum failure leaves the prior runtime untouched. Install and run the selected model, then disconnect networking and run text/vision. Also disconnect during a model download, restart and resume, and verify checksum failure and insufficient disk errors.
- Deny microphone and screen permissions, ensure errors are honest. Grant microphone, start a listening session, speak and pause: partial captions should appear, actionable Whisper commands should be routed while speaking, and end-of-turn should finish any remaining work without duplicate actions. Verify silent replies, automatic resumption, wake phrase with the bubble hidden, stop from the menu, permission revocation, sleep/lock interruption, and the absence of audio files. Repeat with on-device Apple Speech unavailable and Whisper installed; Apple Speech supplies partial revisions and retains its clean final-result fallback.
- Open a benign app like TextEdit. Enable screen context and ask what is visible; check OCR/vision against the actual window. Test permission revocation.
- Use a benign labeled text field or button. Verify an explicit low-risk command runs without a second prompt, while an ambiguous proposal still requires review. Test cancel and confirm on that ambiguous path. Change the target/window before confirming: stale action must fail. Test secure fields do not become targets.
- During live screen streaming, change the visible context while the VLM is thinking and while approval is pending. Verify that planning uses the newest completed OCR and replans rather than rejecting an updating stream, that confirmed actions are invalidated when the live frame or Accessibility snapshot changes, and that low-risk actions execute only after the exact fresh target is revalidated.
- In Maps, explicitly request a routine search or directions action. Verify that Slipstream selects the fresh semantic target, executes only with the user's authorization, and reports an observed change only when the Accessibility snapshot actually changes. If neither the Accessibility snapshot nor its bounded text changes, verify that Slipstream reports the effect as unverified and does not continue the task as though it succeeded. A purely visual map change may remain unverified until visual post-action verification is implemented.
- With a benign labeled button and text field, verify the pointer visibly glides to the exact target before the AX action. Move the window or press Escape during the glide: no press may follow. Repeat with a duplicate label and a moved target.
- On a local practice booking form, say a reservation request containing a name, date, and time. Verify spoken values can be entered without a prompt for each field, an invented value still requires review, and the final Book control shows the collected details before any press. Do not submit a real appointment or payment.
- Try a game with exposed Accessibility controls and a separate canvas-only practice game. For the canvas path, verify the reviewed 8×8 region, visible pointer glide, fresh pre-click validation when the game changes during review, and no click after Escape or an outside click. A different fresh region must receive a new review. Confirm that an unchanged post-click image is reported as unverified and a changed image is not described as proof of game success. Test Retina scaling, a second display with a negative origin, and a moved window.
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

## Voice bubble and download regression
- With another app frontmost and voice enabled, click the text field and Send button on the first click, then press Return. Verify the click is not swallowed, a typed draft is not overwritten by speech, and the latest transcription appears in a selectable card below the pill.
- Let a partial transcription remain visible and click Send; verify it submits once and clears. Let a final utterance finish without clicking and verify automatic submission. If recognition cannot finish, verify the error is visible instead of leaving an unexplained transcript.
- While Whisper is transcribing, revise a partial command and then finish it. Verify stale planner requests are canceled, only an actionable plan starts, an ambiguous partial waits for more context or end-of-turn, and the final result does not execute the same turn twice.
- With Whisper Live, say only the wake phrase and let the final frame arrive. Verify the panel opens without submitting a command; repeat with looping decoder output and verify a non-wake corrupt final is rejected.
- Click the S menu-bar item while the bubble is open and then click outside it. Verify one click toggles once and outside clicks still dismiss without being swallowed.
- In Privacy, use the existing Grant and Settings controls after granting or revoking Screen Recording and per-app Accessibility. Verify the row follows the current target, permission-related capture failures pause automatic retries, other capture failures back off, and returning to Settings never opens another system prompt.
- Download both DMGs and their checksums afresh. On a slim DMG, interrupt a runtime and Whisper model download, restart, and resume; verify pinned size/SHA-256 checks, reuse of a complete partial file, and no append of a full response to an oversized partial.

## Permission handoff

- From Setup → Permissions, open Microphone settings. Confirm the guide appears without taking focus. Choose Back without granting and verify the same step is selected and access remains off.
- Grant Microphone from Settings → Privacy. Check for a green acknowledgement, automatic return to Privacy and live input when listening on launch is enabled. Opening General must keep the waveform active.
- Grant Screen & System Audio Recording. If macOS requests a relaunch, verify the same step appears once on reopening. Capture a window and compare the result to the permission row.
- With Screen Recording already enabled, decline one capture request and verify automatic retries pause without another sheet. Use Grant once to authorize a single retry; verify that a sustained off/on transition can recover without repeated prompts.
- On a Mac with per-app grants, allow one target and leave a second unapproved. Confirm the status follows the intended app and the unapproved one receives no interaction. Grant control of all apps and repeat with both targets. Repeat on an older Mac using global Accessibility. Leaving Settings open must never trigger repeated recording sheets.
- Switch to another app during a grant. Verify the guide yields focus. Return to System Settings and finish the grant. Repeat with a previously installed ad-hoc copy replaced in Applications.

## Voice, routing and workspace actions

- Say “Hey Slippy, open Rider” with Rider installed. Check it launches without manual review. Ask “Play me a YouTube video” with and without browser control and verify the actual browser destination. Check playback with autoplay off and on. Switch tabs mid-request and verify the assistant never presses Play in an unrelated tab. Try “Next tab” in a browser, then try “Reload” in a code editor and verify no browser shortcut is sent. Ask “Order me something to eat” and verify no browser, YouTube or unrelated action runs.

- Run the same requests using Essential, Everyday and Advanced, where supported. Confirm that removing a legacy 0.5B model has no effect and inference stays on loopback.
- Try “What’s going on?”, “Don’t open Chrome” and “How do I quit Chrome?” with Mail and a browser registered. Verify no desktop or web actions run. With the wake phrase required, collapse the panel and check that conversation is ignored.
- With Chrome in front and a different browser set as default, request a song, a Swift tutorial and an explicit search. Check the chosen player, then request a video on YouTube. Verify the search terms exclude the selected service. Check a blocked autoplay and an inaccessible results page separately.
- With all-apps control already enabled, verify both Finder and another app. Return to Slipstream Settings while screen permission is denied. Switching tabs and returning should never open another system prompt.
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
