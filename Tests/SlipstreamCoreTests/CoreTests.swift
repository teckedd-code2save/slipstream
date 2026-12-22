import XCTest
@testable import SlipstreamCore
final class CoreTests: XCTestCase {
    func testSpeechSurfaces() {
        XCTAssertTrue(VoiceActivation.acceptsDirectSpeech(expanded: false, docked: true, requireWakePhrase: false))
        XCTAssertFalse(VoiceActivation.acceptsDirectSpeech(expanded: false, docked: true, requireWakePhrase: true))
        XCTAssertTrue(VoiceActivation.acceptsDirectSpeech(expanded: true, docked: false, requireWakePhrase: true))
        XCTAssertFalse(VoiceActivation.acceptsDirectSpeech(expanded: false, docked: false, requireWakePhrase: false))
    }

    func testDenialStopsStaleCaptureUntilGrantChanges() {
        var consent = ScreenConsent()
        XCTAssertTrue(consent.observe(enabled: true))
        consent.denied()
        XCTAssertFalse(consent.observe(enabled: true))
        XCTAssertFalse(consent.observe(enabled: false))
        XCTAssertTrue(consent.observe(enabled: true))
        XCTAssertFalse(consent.observe(enabled: false))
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
