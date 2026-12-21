import XCTest
@testable import SlipstreamCore
final class CoreTests: XCTestCase {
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
    func testNativeCommandsAreNarrowAndUnambiguous() {
        XCTAssertEqual(NativeCommand.parse("Open Safari"), .openApplication("com.apple.Safari"))
        XCTAssertNil(NativeCommand.parse("open Safari and do something"))
        XCTAssertNil(NativeCommand.parse("open Terminal"))
        XCTAssertEqual(NativeCommand.parse("replace text in \"Search\" with \"hello\""), .replaceText(label: "Search", text: "hello"))
        let command = NativeCommand.parse("press \"Search\"")!
        let a = DecisionCandidate(id: 1, kind: .press, label: "Search")
        let b = DecisionCandidate(id: 2, kind: .press, label: "Search")
        XCTAssertEqual(command.proposal(candidates: [a])?.target, 1)
        XCTAssertNil(command.proposal(candidates: [a,b]))
        XCTAssertNil(command.proposal(candidates: [.init(id: 1, kind: .setText, label: "Search")]))
    }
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
    func testQuestionsNeverRequireControls() {
        let button = DecisionCandidate(id: 2, kind: .press, label: "Next")
        for objective in ["Hello", "What is 19 plus 23?", "Can you hear me?", "Read the number", "How do I press Next?"] {
            let question = DecisionRequest(objective: objective, context: "", image: nil, candidates: [button])
            XCTAssertFalse(question.shouldPlanAction)
        }
        let unattached = DecisionRequest(objective: "Press Next", context: "", image: nil, candidates: [])
        XCTAssertFalse(unattached.shouldPlanAction)
        XCTAssertFalse(unattached.validated(.init(action: .press, target: 23, text: "42")))
        XCTAssertTrue(unattached.validated(.init(action: .answer, target: nil, text: "42")))
    }
    func testExplicitControlRequestStillRequiresValidTargets() {
        let button = DecisionCandidate(id: 2, kind: .press, label: "Next")
        let request = DecisionRequest(objective: "Could you please click Next?", context: "", image: nil, candidates: [button])
        XCTAssertTrue(request.shouldPlanAction)
        XCTAssertTrue(request.validated(.init(action: .press, target: 2, text: "Next")))
        XCTAssertFalse(request.validated(.init(action: .press, target: 23, text: "Next")))
        XCTAssertFalse(request.validated(.init(action: .setText, target: 2, text: "Next")))
    }
}
