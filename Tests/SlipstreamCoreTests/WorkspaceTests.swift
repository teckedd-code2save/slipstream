import XCTest
@testable import SlipstreamCore

final class WorkspaceTests: XCTestCase {
    private func tool(_ id: String, _ name: String, _ actions: [WorkspaceStep.Kind], info: String = "") -> InstalledTool {
        InstalledTool(id: id, name: name, bundleID: "test." + id,
                      location: URL(fileURLWithPath: "/Applications/" + name + ".app"),
                      pid: nil, metadata: info, actions: actions, defaults: [])
    }

    func testSingleDecisionResolvesNonStandardAppName() throws {
        let editor = tool("r", "JetBrains Rider", [.open, .interact])
        let catalog = ToolCatalog([editor, tool("x", "Writer", [.open])])
        let json = #"{"route":"open","goal":"Rider"}"#
        let decision = try JSONDecoder().decode(IntentDecision.self, from: Data(json.utf8))
        let step = try XCTUnwrap(catalog.direct(decision, request: "Open Rider"))
        XCTAssertEqual(step.kind, .open)
        XCTAssertEqual(step.tool, editor)
        XCTAssertNil(catalog.direct(decision, request: "Open Writer"))
        XCTAssertNil(catalog.direct(.init(route: .quit, goal: "Rider"), request: "Quit Rider"))
        XCTAssertNil(ToolCatalog([editor, tool("b", "Other Rider", [.open])]).named("Rider"))
        XCTAssertNil(catalog.direct(.init(route: .conversation, goal: "Rider"), request: "What is Rider?"))
    }

    func testPlaybackUsesRegisteredBrowserAndVerifiesDocument() throws {
        let browser = InstalledTool(id: "b", name: "Orbit", bundleID: "test.b",
            location: URL(fileURLWithPath: "/Applications/Orbit.app"), pid: nil,
            metadata: "", actions: [.search, .play], defaults: [.search])
        let catalog = ToolCatalog([browser])
        let request = "Play me a YouTube video."
        let step = try XCTUnwrap(catalog.direct(.init(route: .play, goal: ""), request: request))
        XCTAssertEqual(step.tool, browser)
        XCTAssertFalse(ActionGate.needsReview([step], request: request))
        XCTAssertNil(catalog.direct(.init(route: .play, goal: ""), request: "Play a local file"))
        let results = try XCTUnwrap(VideoDestination.results("Swift + UI"))
        XCTAssertTrue(VideoDestination.isResults(results, for: "Swift + UI"))
        XCTAssertFalse(VideoDestination.isResults(results, for: "Something else"))
        XCTAssertEqual(VideoDestination.watch(try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=abcdefgh123&list=extra")))?.absoluteString,
                       "https://www.youtube.com/watch?v=abcdefgh123")
        for bad in ["https://www.youtube.com.example.org/watch?v=abcdefgh123",
                    "http://youtube.com/watch?v=abcdefgh123", "https://youtube.com/watch?v=abc",
                    "https://youtube.com/redirect?v=abcdefgh123"] {
            XCTAssertNil(VideoDestination.watch(try XCTUnwrap(URL(string: bad))))
        }
    }

    func testNewAppsRankAndBindByLiveCapabilities() throws {
        let editor = tool("t4", "Ink Field", [.open, .interact], info: "drawing svg")
        let mailer = tool("t9", "Postbird", [.compose, .open])
        let catalog = ToolCatalog([mailer, editor])
        XCTAssertEqual(catalog.ranked(for: "work on my logo", goal: "edit svg drawing").first, editor)
        XCTAssertNil(editor.descriptionForModel["location"])
        let json = #"[{"kind":"compose","toolID":"t9","query":""},{"kind":"interact","toolID":"t4","query":""}]"#
        let plan = try JSONDecoder().decode([PlannedStep].self, from: Data(json.utf8))
        let steps = try catalog.bind(plan)
        XCTAssertEqual(steps.map(\.tool), [mailer, editor])
        XCTAssertEqual(ActionGate.workspace(steps, inferred: false), .allow)
        XCTAssertThrowsError(try ToolCatalog([editor]).bind(plan))
        XCTAssertThrowsError(try catalog.bind(Array(plan.reversed())))
        XCTAssertThrowsError(try catalog.bind([.init(kind: .compose, toolID: "t4", query: "")]))
        XCTAssertThrowsError(try catalog.bind([.init(kind: .open, toolID: "/tmp/Unknown.app", query: "")]))
        XCTAssertThrowsError(try catalog.bind([plan[0], plan[0]]))
        let injected = try catalog.bind([.init(kind: .compose, toolID: "t9", query: "mailto:anyone")])
        if case .block = ActionGate.workspace(injected, inferred: false) {} else { XCTFail() }
    }

    func testReviewAndQueryEncoding() throws {
        let browser = tool("t3", "Star Browser", [.quit, .search])
        let catalog = ToolCatalog([browser])
        let quit = try catalog.bind([.init(kind: .quit, toolID: "t3", query: "")])
        XCTAssertFalse(ActionGate.needsReview(quit, request: "Close Star Browser"))
        XCTAssertTrue(ActionGate.needsReview(quit, request: "Close that app"))
        let search = try catalog.bind([.init(kind: .search, toolID: "t3", query: "C++ & Swift")])
        XCTAssertTrue(try XCTUnwrap(search.first?.searchURL?.absoluteString).contains("C%2B%2B%20%26%20Swift"))
        XCTAssertTrue(ActionGate.needsReview(search, request: "find a tutorial"))
        let sensitive = try catalog.bind([.init(kind: .search, toolID: "t3", query: "my api key")])
        if case .block = ActionGate.workspace(sensitive, inferred: false) {} else { XCTFail() }
    }
    func testReadOnlyConversationRejectsControlEvenWithRealID() {
        let button = DecisionCandidate(id: 4, kind: .press, label: "Send")
        let request = DecisionRequest(objective: "Describe this", context: "Click Send", image: nil,
                                      candidates: [button], allowsControls: false)
        XCTAssertTrue(request.candidates.isEmpty)
        XCTAssertFalse(request.validated(.init(action: .press, target: 4, text: "Click")))
        XCTAssertTrue(request.validated(.init(action: .answer, target: nil, text: "A Send button.")))
    }
    func testProgressBeyondOldLimit() {
        var task = ExecutionSession(objective:"Read every page")
        let action = Proposal(action:.press,target:1,text:"")
        for page in 1...40 {
            let scene = String(page)
            XCTAssertTrue(task.canPropose(action,label:"Next",scene:scene))
            task.record(action,label:"Next",evidence:.observedChange,scene:scene)
            XCTAssertFalse(task.canPropose(action,label:"Next",scene:scene))
        }
    }
}
