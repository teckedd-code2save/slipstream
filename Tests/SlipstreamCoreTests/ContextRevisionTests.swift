import XCTest
@testable import SlipstreamCore

final class ContextRevisionTests: XCTestCase {
    func testMatchingSnapshotIsAccepted() {
        let original = ContextRevision(screenFrameID: 10, accessibilitySignature: 20)
        let current = ContextRevision(screenFrameID: 10, accessibilitySignature: 20)
        XCTAssertTrue(original.matches(current))
        XCTAssertTrue(original.matches(current, requireSameScreenFrame: true))
    }

    func testAccessibilityChangeAlwaysInvalidatesSnapshot() {
        let original = ContextRevision(screenFrameID: 10, accessibilitySignature: 20)
        let current = ContextRevision(screenFrameID: 10, accessibilitySignature: 21)
        XCTAssertFalse(original.matches(current))
        XCTAssertFalse(original.matches(current, requireSameScreenFrame: true))
        XCTAssertFalse(original.matches(nil))
    }

    func testConfirmedActionRequiresSameLiveFrame() {
        let original = ContextRevision(screenFrameID: 10, accessibilitySignature: 20)
        let current = ContextRevision(screenFrameID: 11, accessibilitySignature: 20)
        // A low-risk action may proceed only after its exact AX target is
        // revalidated by the executor. A confirmed action requires the frame.
        XCTAssertTrue(original.matches(current))
        XCTAssertFalse(original.matches(current, requireSameScreenFrame: true))
    }

    func testNewCaptureStreamCannotReuseOldFrameNumber() {
        let original = ContextRevision(screenFrameID: 10, accessibilitySignature: 20, screenStreamID: UUID())
        let current = ContextRevision(screenFrameID: 10, accessibilitySignature: 20, screenStreamID: UUID())
        XCTAssertFalse(original.matches(current, requireSameScreenFrame: true))
    }

    func testMissingFrameCannotAuthorizeALaterLiveFrame() {
        let original = ContextRevision(accessibilitySignature: 20)
        let live = ContextRevision(screenFrameID: 10, accessibilitySignature: 20, screenStreamID: UUID())
        XCTAssertFalse(original.matches(live, requireSameScreenFrame: true))
        XCTAssertTrue(original.matches(ContextRevision(accessibilitySignature: 20), requireSameScreenFrame: true))
    }

    func testDecisionRequestCarriesVolatileRevision() {
        let revision = ContextRevision(screenFrameID: 10, accessibilitySignature: 20)
        let request = DecisionRequest(objective: "Press Send", context: "Target 1",
                                      image: nil, candidates: [], contextRevision: revision)
        XCTAssertEqual(request.contextRevision, revision)
    }
}
