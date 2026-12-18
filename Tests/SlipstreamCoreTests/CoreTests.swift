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
