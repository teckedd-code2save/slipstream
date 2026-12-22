import XCTest
@testable import SlipstreamCore

final class WorkspaceTests: XCTestCase {
    func testBrowserChainAndIDEs() {
        XCTAssertEqual(WorkspacePlan.parse("Open Chrome, search for Swift concurrency, then open Rider."), [
            .init(.search, app: "chrome", query: "Swift concurrency"), .init(.open, app: "Rider")
        ])
        XCTAssertEqual(WorkspacePlan.parse("Please launch VS Code and then switch to Safari"), [
            .init(.open, app: "VS Code"), .init(.focus, app: "Safari")
        ])
        XCTAssertEqual(WorkspacePlan.parse("Close IntelliJ and open Xcode"), [
            .init(.quit, app: "IntelliJ"), .init(.open, app: "Xcode")
        ])
        XCTAssertEqual(WorkspacePlan.parse("hide Slack"), [.init(.hide, app: "Slack")])
        XCTAssertNil(WorkspacePlan.parse("Tell me how to open Chrome"))
        XCTAssertNil(WorkspacePlan.parse("Open Safari and do something"))
        XCTAssertNil(WorkspacePlan.parse("Close this tab"))
        XCTAssertNil(WorkspacePlan.parse("Open Safari\nquit Notes"))
        XCTAssertNil(WorkspacePlan.parse("open my project in Rider"))
    }
    func testSearchEncoding() throws {
        let step = try XCTUnwrap(WorkspacePlan.parse("Search for C++ & C# in Firefox")?.first)
        XCTAssertEqual(step.app, "firefox")
        let url = try XCTUnwrap(step.searchURL)
        XCTAssertEqual(url.host, "www.google.com")
        XCTAssertEqual(url.scheme, "https")
        XCTAssertTrue(url.absoluteString.contains("%2B%2B"))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [URLQueryItem(name: "q", value: "C++ & C#")])
        XCTAssertEqual(WorkspacePlan.parse("Search for Accra")?.first?.app, "default browser")
    }
    func testGate() {
        let direct = WorkspaceStep(.open, app: "Rider")
        XCTAssertEqual(ActionGate.workspace([direct], inferred: false), .allow)
        XCTAssertEqual(ActionGate.workspace([direct], inferred: true), .confirm)
        XCTAssertEqual(ActionGate.workspace([direct,.init(.quit,app:"Xcode")], inferred:false), .allow)
        let invalid: [[WorkspaceStep]] = [[],[.init(.open,app:"/tmp/a.app")],
            [.init(.open,app:"file:malicious")],[.init(.quit,app:"Slipstream")],
            [.init(.focus,app:"Rider",query:"extra")],[.init(.search,app:"Chrome",query:"API key abc")],
            [.init(.search,app:"Chrome",query:"")]]
        for steps in invalid {
            guard case .block = ActionGate.workspace(steps,inferred:false) else { XCTFail("Invalid plan was permitted"); continue }
        }
        let press = Proposal(action:.press,target:1,text:"")
        XCTAssertEqual(ActionGate.control(press,label:"Back",objective:"Go back"),.allow)
        XCTAssertEqual(ActionGate.control(press,label:"Back",objective:"Read this page"),.confirm)
        XCTAssertEqual(ActionGate.control(press,label:"Send",objective:"Click Send"),.confirm)
        guard case .block = ActionGate.control(press,label:"Pay now",objective:"Click Pay now") else { return XCTFail("Sensitive control allowed") }
    }
    func testFallbackAndInvalidPlans() {
        XCTAssertEqual(IntentRoute.fallback("Bring up my browser"), .workspace)
        XCTAssertEqual(IntentRoute.fallback("Click settings"), .controls)
        XCTAssertEqual(IntentRoute.fallback("What is this?"), .conversation)
        XCTAssertThrowsError(try JSONDecoder().decode(WorkspaceStep.self, from: Data(#"{"kind":"shell","app":"Terminal","query":"text"}"#.utf8)))
    }
}

extension WorkspaceTests {
    func testReadOnlyConversationRejectsControlEvenWithRealID() {
        let button = DecisionCandidate(id: 4, kind: .press, label: "Send")
        let request = DecisionRequest(objective: "Describe this", context: "Click Send", image: nil,
                                      candidates: [button], allowsControls: false)
        XCTAssertTrue(request.candidates.isEmpty)
        XCTAssertFalse(request.validated(.init(action: .press, target: 4, text: "Click")))
        XCTAssertTrue(request.validated(.init(action: .answer, target: nil, text: "A Send button.")))
        XCTAssertEqual(IntentRoute.resolve("How do I open Chrome?", prediction: .workspace), .conversation)
        XCTAssertEqual(IntentRoute.resolve("Click Search", prediction: .conversation), .controls)
        XCTAssertNil(NativeCommand.parse("replace text in with value"))
    }
    func testHandoffHasAnExplicitDestinationAndBoundedTail() throws {
        let handoff = try XCTUnwrap(ControlHandoff.parse("Open Notes, then click New Note"))
        XCTAssertEqual(handoff.steps, [.init(.open, app: "Notes")])
        XCTAssertEqual(handoff.objective, "click New Note")
        XCTAssertNotNil(ControlHandoff.parse("Switch to Safari and press Back"))
        XCTAssertNil(ControlHandoff.parse("Hide Safari then click New Tab"))
        XCTAssertNil(ControlHandoff.parse("Search for Swift then click First"))
        XCTAssertNil(WorkspacePlan.parse("Search for Swift then click First"))
        XCTAssertNil(ControlHandoff.parse("Quit Rider then click OK"))
    }
    func testResolveControlsByNameWithoutGuessing() throws {
        let button = DecisionCandidate(id: 5, kind: .press, label: "New Note")
        let field = DecisionCandidate(id: 7, kind: .setText, label: "New Note")
        XCTAssertEqual(try ControlResolver.match("Click new note.", candidates: [button, field])?.target, 5)
        XCTAssertNil(try ControlResolver.match("Click note", candidates: [button]))
        XCTAssertThrowsError(try ControlResolver.match("Click New Note", candidates: [button, button]))
    }
}

extension WorkspaceTests {
    func testProgressBeyondOldLimit() {
        var task = ExecutionSession(objective:"Read every page")
        let action = Proposal(action:.press,target:1,text:"")
        for page in 1...40 {
            let scene = String(page)
            XCTAssertTrue(task.canPropose(action,label:"Next",scene:scene))
            task.record(action,label:"Next",evidence:.observedChange,scene:scene)
            XCTAssertFalse(task.canPropose(action,label:"Next",scene:scene))
        }
        XCTAssertEqual(ActionGate.workspace(Array(repeating: .init(.open, app:"Notes"), count:10), inferred:false),.allow)
    }
}

extension WorkspaceTests {
    func testDirectBrowserQuit() throws {
        let steps = try XCTUnwrap(WorkspacePlan.parse("Close Google Chrome"))
        XCTAssertEqual(ActionGate.workspace(steps, inferred:false),.allow)
        XCTAssertEqual(ActionGate.workspace(steps, inferred:true),.confirm)
    }
}

extension WorkspaceTests {
    func testGoalToTool() {
        XCTAssertEqual(WorkspacePlan.parse("I need to send a mail"), [ToolIntent.composeEmail.step])
        XCTAssertEqual(ToolIntent.composeEmail.destination?.absoluteString, "mailto:")
        XCTAssertEqual(ToolIntent.match("I want to draft an email in Outlook"), .outlookDraft)
        XCTAssertEqual(ToolIntent.match("Schedule a meeting"), .calendar)
        XCTAssertEqual(ToolIntent.match("I need to pair my headphones"), .bluetooth)
        XCTAssertEqual(ToolIntent.match("I need to change Wi-Fi settings"), .wifi)
        XCTAssertEqual(ToolIntent.match("Take a note"), .notes)
        XCTAssertEqual(WorkspacePlan.parse("I need to open Rider"), [.init(.open, app:"Rider")])
        XCTAssertNil(WorkspacePlan.parse("How do I send a mail?"))
        XCTAssertNil(WorkspacePlan.parse("I don't want to send an email"))
        XCTAssertNil(WorkspacePlan.parse("I need to know how to send an email"))
        XCTAssertNil(ToolIntent.match("I need to send a mail or create a reminder"))
        guard case .block = ActionGate.workspace([.init(.prepare, app:"unknown")],inferred:false) else { return XCTFail() }
    }
}
