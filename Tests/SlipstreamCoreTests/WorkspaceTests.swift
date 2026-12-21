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
        XCTAssertEqual(ActionGate.workspace([direct,.init(.quit,app:"Safari")], inferred:false), .confirm)
        let invalid: [[WorkspaceStep]] = [[],Array(repeating: direct, count:9),[.init(.open,app:"/tmp/a.app")],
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
