import XCTest
@testable import SlipstreamCore
final class CoreTests: XCTestCase {
    func testBubbleSubmissionKeepsTypedDraftAndUsesTranscriptAsFallback() {
        XCTAssertEqual(BubbleSubmission.input(prompt: "  type this  ", transcript: "heard this"), "type this")
        XCTAssertEqual(BubbleSubmission.input(prompt: " \n ", transcript: "  heard this  "), "heard this")
        XCTAssertTrue(BubbleSubmission.isEmpty(" \n\t "))
        XCTAssertFalse(BubbleSubmission.isEmpty("hello"))
    }

    func testSpeechSurfaces() {
        XCTAssertTrue(VoiceActivation.acceptsDirectSpeech(expanded: false, docked: true, requireWakePhrase: false))
        XCTAssertFalse(VoiceActivation.acceptsDirectSpeech(expanded: false, docked: true, requireWakePhrase: true))
        XCTAssertTrue(VoiceActivation.acceptsDirectSpeech(expanded: true, docked: false, requireWakePhrase: true))
        XCTAssertFalse(VoiceActivation.acceptsDirectSpeech(expanded: false, docked: false, requireWakePhrase: false))
    }

    func testCaptureDenialDoesNotRewritePassivePermissionStatus() {
        let start = Date()
        var consent = ScreenConsent()
        XCTAssertTrue(consent.observe(enabled: true, now: start))
        consent.denied(now: start)
        XCTAssertTrue(consent.observe(enabled: true, now: start.addingTimeInterval(0.1)), "The System Settings grant is a separate signal")
        XCTAssertFalse(consent.captureAllowed, "A denied capture must not retry in a loop")
        XCTAssertFalse(consent.observe(enabled: false, now: start.addingTimeInterval(0.2)))
        XCTAssertTrue(consent.observe(enabled: true, now: start.addingTimeInterval(0.3)))
        XCTAssertFalse(consent.captureAllowed, "A transient preflight false reading must not clear denial")
        XCTAssertFalse(consent.observe(enabled: false, now: start.addingTimeInterval(0.4)))
        XCTAssertTrue(consent.observe(enabled: true, now: start.addingTimeInterval(1.5)))
        XCTAssertTrue(consent.captureAllowed, "A sustained off/on grant transition permits a new attempt")
    }

    func testExplicitCaptureRetryClearsSuppressionWithoutErasingGrantHistory() {
        let start = Date()
        var consent = ScreenConsent()
        XCTAssertTrue(consent.observe(enabled: true, now: start))
        consent.denied(now: start)
        XCTAssertFalse(consent.captureAllowed)
        XCTAssertFalse(consent.observe(enabled: false, now: start.addingTimeInterval(0.1)))
        consent.retry()
        XCTAssertTrue(consent.captureAllowed)
        XCTAssertTrue(consent.hasBeenDisabled(now: start.addingTimeInterval(1.2)),
                      "An explicit capture retry must not rewrite the raw toggle history")
        XCTAssertTrue(consent.observe(enabled: true, now: start.addingTimeInterval(1.2)))
    }

    func testProfiles() {
        XCTAssertEqual(ModelProfile.recommended(ramGB: 16, freeGB: 40, appleSilicon: true), .everyday)
        XCTAssertEqual(ModelProfile.recommended(ramGB: 32, freeGB: 40, appleSilicon: true), .advanced)
        XCTAssertEqual(ModelProfile.recommended(ramGB: 32, freeGB: 40, appleSilicon: false), .essential)
        XCTAssertNil(ModelProfile.recommended(ramGB: 2, freeGB: 50, appleSilicon: true))
        XCTAssertNil(ModelProfile.recommended(ramGB: 16, freeGB: 1, appleSilicon: true))
    }
    func testProgress() throws {
        let event = try JSONDecoder().decode(PullEvent.self, from: Data(#"{"status":"pulling","total":10,"completed":6}"#.utf8))
        XCTAssertEqual(event.fraction, 0.6)
        let complete = try JSONDecoder().decode(PullEvent.self, from: Data(#"{"status":"success"}"#.utf8))
        XCTAssertNil(complete.fraction)
    }
    func testFailClosedActions() throws {
        XCTAssertTrue(Proposal(action: .press, target: 1, text: "").validate(allowed: [1: .press]))
        XCTAssertFalse(Proposal(action: .press, target: 2, text: "").validate(allowed: [1: .press]))
        XCTAssertFalse(Proposal(action: .setText, target: 1, text: "hi").validate(allowed: [1: .press]))
        XCTAssertFalse(Proposal(action: .answer, target: 2, text: "hi").validate(allowed: [:]))
        XCTAssertThrowsError(try JSONDecoder().decode(Proposal.self, from: Data(#"{"action":"shell","text":"rm -rf"}"#.utf8)))
    }
}

extension CoreTests {
    func testExecutionBoundsAndEvidence() {
        var task = ExecutionSession(objective: "two steps", maximumSteps: 2)
        let a = Proposal(action: .press, target: 1, text: "reason")
        XCTAssertTrue(task.canPropose(a, label: "Next"))
        task.record(a, label: "Next", evidence: .observedChange)
        XCTAssertFalse(task.canPropose(.init(action: .press, target: 5, text: "different reason"), label: "Next"))
        XCTAssertTrue(task.canPropose(a, label: "Other"))
        task.record(a, label: "Other", evidence: .unverified)
        XCTAssertFalse(task.canContinue)
        XCTAssertFalse(ActionEvidence.unverified.permitsContinuation)
        XCTAssertTrue(ActionEvidence.verifiedText.permitsContinuation)
    }
    func testDecisionValidationRejectsDuplicateIDs() {
        let a = DecisionCandidate(id: 1, kind: .press, label: "A")
        let p = Proposal(action: .press, target: 1, text: "")
        XCTAssertTrue(DecisionRequest(objective: "", context: "", image: nil, candidates: [a]).validated(p))
        XCTAssertFalse(DecisionRequest(objective: "", context: "", image: nil, candidates: [a,a]).validated(p))
    }
    func testContextualDecisionFlagIsExplicit() {
        let ordinary = DecisionRequest(objective: "request", context: "", image: nil, candidates: [])
        XCTAssertFalse(ordinary.contextual)
        let contextual = DecisionRequest(objective: "request", context: "visible", image: nil,
                                         candidates: [], conversation: "earlier", contextual: true)
        XCTAssertTrue(contextual.contextual)
    }
}

extension CoreTests {
    func testVoiceAddressing() {
        XCTAssertTrue(VoiceActivation.isWakeWord("Hey Slipstream!"))
        XCTAssertFalse(VoiceActivation.isWakeWord("Slipstream open Safari"))
        XCTAssertEqual(VoiceActivation.command(from: "Hey Slipstream, open Safari."), "open Safari")
        XCTAssertEqual(VoiceActivation.command(from: "Slip Stream confirm"), "confirm")
        XCTAssertNil(VoiceActivation.command(from: "I heard Slipstream can open Safari"))
        XCTAssertNil(VoiceActivation.command(from: "Slipstreaming open Safari"))
        XCTAssertNil(VoiceActivation.command(from: "Slipstream"))
    }
    func testConversationMemoryIsBoundedAndClearable() {
        var memory = ConversationMemory()
        for index in 0..<10 { memory.record(question: "Question \(index)", answer: "Answer \(index)") }
        XCTAssertFalse(memory.context.contains("Question 0"))
        XCTAssertTrue(memory.context.contains("Question 9"))
        XCTAssertLessThanOrEqual(memory.context.count, 2400)
        memory.clear()
        XCTAssertTrue(memory.context.isEmpty)
        XCTAssertEqual(ExecutionSession(objective: "multi-step", maximumSteps: 100).maximumSteps, 100)
    }
}

extension CoreTests {
    func testOverlappingWhisperRevisions() {
        XCTAssertEqual(SpeechRevision.merge("open Chrome and", "Chrome and search"), "open Chrome and search")
        XCTAssertEqual(SpeechRevision.merge("", "  hello there"), "hello there")
    }

    func testCumulativeWhisperRevisionsReplaceInsteadOfAppending() {
        var transcript = ""
        for revision in [" Open Chrome ", " Open Chrome and search ", " Open Chrome and search for Swift concurrency "] {
            transcript = SpeechRevision.latest(revision)
        }
        XCTAssertEqual(transcript, "Open Chrome and search for Swift concurrency")
        XCTAssertEqual(SpeechRevision.latest("Good evening"), "Good evening")
        XCTAssertEqual(SpeechRevision.latest(""), "",
                       "An empty final must not promote an earlier partial")
    }

    func testIncrementalMergeNeverAppendsUnrelatedHypotheses() {
        XCTAssertEqual(SpeechRevision.merge("Open Chrome", "Good evening"), "Good evening")
        XCTAssertEqual(SpeechRevision.merge("Open Chrome", ""), "",
                       "An empty final must not promote an earlier partial")
    }

    func testFinalCaptionKeepsWakeOnlyPrefixAndRejectsCorruption() {
        let noisyWake = "Slibi. Hey Slibi. " + String(repeating: "Hattie, ", count: 32)
        let cleaned = SpeechRevision.usable(noisyWake)
        XCTAssertTrue(VoiceActivation.isWakeWord(cleaned))
        XCTAssertEqual(SpeechRevision.finalCaption(noisyWake), cleaned)
        XCTAssertNil(SpeechRevision.finalCaption("Hattie Hattie Hattie Hattie"))
        XCTAssertEqual(SpeechRevision.finalCaption("  Open Chrome  "), "Open Chrome")
        XCTAssertNil(SpeechRevision.finalCaption(" \n "))
    }
}

extension CoreTests {
    func testWindowContextDefaultsAndOverrides() throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        XCTAssertTrue(WindowContextPreference.read(prefs))
        prefs.set(false, forKey: "voiceWindowContext")
        XCTAssertFalse(WindowContextPreference.read(prefs))
        prefs.set(true, forKey: "windowContext")
        XCTAssertTrue(WindowContextPreference.read(prefs))
        prefs.set(false, forKey: "windowContext")
        XCTAssertFalse(WindowContextPreference.read(prefs))
    }
}

extension CoreTests {
    func testNoisyWakeAndRepeatedDecoderOutput() {
        let caption = "Slibi. Hey Slibi. " + String(repeating: "Hattie, ", count: 32)
        let cleaned = SpeechRevision.usable(caption)
        XCTAssertTrue(VoiceActivation.isWakeWord(cleaned))
        XCTAssertNil(VoiceActivation.command(from: cleaned))
        XCTAssertEqual(VoiceActivation.command(from: "Hey Slibi, open Calendar."), "open Calendar")
        XCTAssertEqual(SpeechRevision.usable("quit Safari. Go now, go now, go now."), "")
        XCTAssertEqual(SpeechRevision.usable("Hattie Hattie Hattie Hattie"), "")
        XCTAssertEqual(SpeechRevision.usable("search for very very good"), "search for very very good")
        XCTAssertNil(VoiceActivation.command(from: "They said hey Slibi open Calendar"))
    }

    func testSpokenNamesAndPunctuation() {
        for name in ["Hey, Slipstream!", "Hey... Slip Stream", "Slippy", "Hey, Slippy!", "Slip-stream"] {
            XCTAssertTrue(VoiceActivation.isWakeWord(name))
            XCTAssertEqual(VoiceActivation.command(from: name + ", Open Chrome."), "Open Chrome")
        }
        XCTAssertEqual(VoiceActivation.command(from: "Slippy, search for C++"), "search for C++")
        XCTAssertNil(VoiceActivation.command(from: "Not now Slippy"))
        XCTAssertNil(VoiceActivation.command(from: "Slippystone open Chrome"))
        XCTAssertFalse(VoiceActivation.isWakeWord("Hey"))
        XCTAssertEqual(VoiceActivation.command(from: "Hey, Slip Pee, open Calendar!"), "open Calendar")
        XCTAssertTrue(VoiceActivation.isWakeWord("Hey Sleepy"))
        XCTAssertNil(VoiceActivation.command(from: "Sleepy people"))
        XCTAssertNil(VoiceActivation.command(from: "Slipping through"))
    }
}

extension CoreTests {
    func testLaunchListeningDefaultsAndOptOut() throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        XCTAssertTrue(LaunchListening.enabled(in: prefs))
        prefs.set(false, forKey: "listenOnLaunch")
        XCTAssertFalse(LaunchListening.enabled(in: prefs))
    }
    func testBackgroundStartRequiresSetupAndPermissionAndIsIdempotent() {
        for mask in 0..<32 {
            let start = LaunchListening.shouldStart(enabled: mask & 1 != 0, ready: mask & 2 != 0,
                microphoneEnabled: mask & 4 != 0, authorized: mask & 8 != 0, alreadyListening: mask & 16 != 0)
            XCTAssertEqual(start, mask == 15)
        }
        XCTAssertTrue(VoiceActivation.isWakeWord("Hey Slippy"))
        XCTAssertEqual(VoiceActivation.command(from: "Hey Slippy, open Chrome."), "open Chrome")
        XCTAssertNil(VoiceActivation.command(from: "Open Chrome"))
    }

    func testPermissionVisitKeepsStepUntilRealGrantOrBack() throws {
        let now = Date()
        var visit = PermissionVisit(permission: "accessibility", destination: .setup, bundleID: "example.app", started: now)
        XCTAssertEqual(visit.observe(settingsActive: false, returned: true, allowed: false), .opening)
        XCTAssertEqual(visit.observe(settingsActive: true, returned: false, allowed: false), .waiting)
        let saved = try JSONEncoder().encode(visit)
        var resumed = try JSONDecoder().decode(PermissionVisit.self, from: saved)
        XCTAssertEqual(resumed, visit)
        XCTAssertEqual(resumed.observe(settingsActive: false, returned: false, allowed: false), .waiting)
        XCTAssertEqual(resumed.observe(settingsActive: false, returned: true, allowed: false), .returned)
        XCTAssertEqual(visit.observe(settingsActive: true, returned: false, allowed: true), .granted)
        XCTAssertEqual(visit.observe(settingsActive: true, returned: false, allowed: true, now: now.addingTimeInterval(601)), .expired)
    }
    func testNativeGrantWithoutSettings() {
        var visit = PermissionVisit(permission: "microphone", destination: .settings, bundleID: nil)
        XCTAssertEqual(visit.observe(settingsActive: false, returned: true, allowed: true), .granted)
        XCTAssertFalse(visit.enteredSettings)
    }
}


extension CoreTests {
    func testConversationSelectivityAndWakeRecovery() {
        XCTAssertTrue(ConversationMemory.isFollowUp("What about Germany?"))
        XCTAssertTrue(ConversationMemory.isFollowUp("Why?"))
        XCTAssertFalse(ConversationMemory.isFollowUp("What is the capital of Ghana?"))
        XCTAssertFalse(ConversationMemory.isFollowUp("Name one planet."))
        XCTAssertTrue(ConversationMemory.referencesVisibleContext("Summarize this page"))
        XCTAssertFalse(ConversationMemory.referencesVisibleContext("What is 2 + 2?"))
        XCTAssertFalse(ConversationMemory.referencesVisibleContext("Write a Python function to reverse a string."))

        var normal = WakeRecovery()
        XCTAssertFalse(normal.wake(.system), "No resume when listening was off before sleep")
        normal.sleep(.system, listening: true)
        normal.sleep(.display, listening: false)
        XCTAssertTrue(normal.isSuspended)
        XCTAssertTrue(normal.wake(.display), "A missed system wake must not strand listening")
        XCTAssertFalse(normal.isSuspended)
        XCTAssertFalse(normal.awaitingResume)

        var locked = WakeRecovery()
        locked.sleep(.session, listening: true)
        locked.sleep(.system, listening: false)
        XCTAssertFalse(locked.wake(.system), "Stay suspended until the session is active")
        XCTAssertTrue(locked.wake(.session))
        XCTAssertFalse(locked.isSuspended)

        var stale = WakeRecovery()
        stale.sleep(.session, listening: true)
        XCTAssertTrue(stale.userResume(), "Explicit user interaction clears a missed wake")
        XCTAssertFalse(stale.isSuspended)
        XCTAssertFalse(stale.awaitingResume)
        XCTAssertFalse(stale.userResume(), "Resume only once")
    }
}


extension CoreTests {
    func testQuickArithmetic() {
        XCTAssertEqual(QuickAnswer.arithmetic("What is 17 times 23?"), "17 times 23 is 391.")
        XCTAssertEqual(QuickAnswer.arithmetic("What is 2 + 2?"), "2 + 2 is 4.")
        XCTAssertEqual(QuickAnswer.arithmetic("Calculate 2 + 2 * 3"), "2 + 2 * 3 is 8.")
        XCTAssertEqual(QuickAnswer.arithmetic("What's 10 divided by 4?"), "10 divided by 4 is 2.5.")
        XCTAssertEqual(QuickAnswer.arithmetic("solve (1 + 2) * 3"), "(1 + 2) * 3 is 9.")
        XCTAssertNil(QuickAnswer.arithmetic("What is 42?"))
        XCTAssertNil(QuickAnswer.arithmetic("What is the capital of Ghana?"))
        XCTAssertNil(QuickAnswer.arithmetic("What is 5 divided by 0?"))
    }
}

extension CoreTests {
    func testSpeechEndpointRequiresSpeechAndSustainedSilence() {
        var endpoint = SpeechEndpoint(minimumSpeechDuration: 0.2, minimumSilenceDuration: 0.5)
        XCTAssertNil(endpoint.sample(rms: 0.0001, duration: 0.1))
        XCTAssertNil(endpoint.sample(rms: 0.1, duration: 0.1))
        XCTAssertEqual(endpoint.sample(rms: 0.1, duration: 0.1), .speechStarted)
        XCTAssertNil(endpoint.sample(rms: 0.0, duration: 0.2))
        XCTAssertNil(endpoint.sample(rms: 0.1, duration: 0.1))
        XCTAssertNil(endpoint.sample(rms: 0.0, duration: 0.2))
        XCTAssertEqual(endpoint.sample(rms: 0.0, duration: 0.3), .speechEnded)

        var shortBurst = SpeechEndpoint(minimumSpeechDuration: 0.2, minimumSilenceDuration: 0.5)
        XCTAssertNil(shortBurst.sample(rms: 0.1, duration: 0.1))
        XCTAssertNil(shortBurst.sample(rms: 0.0, duration: 0.5))
    }

    func testConversationEventMemoryIsBoundedAndClearable() {
        var memory = ConversationMemory()
        for index in 0..<10 { memory.recordEvent("Event \(index)") }
        XCTAssertEqual(memory.recentEvents.count, 6)
        XCTAssertFalse(memory.recentEvents.contains("Event 0"))
        XCTAssertTrue(memory.recentEvents.contains("Event 9"))
        XCTAssertLessThanOrEqual(memory.eventContext.count, 1200)
        memory.clear()
        XCTAssertTrue(memory.recentEvents.isEmpty)
        XCTAssertTrue(memory.eventContext.isEmpty)
    }
}
