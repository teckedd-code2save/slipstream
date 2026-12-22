// swiftc Sources/SlipstreamCore/*.swift scripts/evaluate-routing.swift -o /tmp/evaluate-routing
// Run against a local Ollama instance. No app is opened and no desktop data is used.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main struct EvaluateRouting {
    struct Chat: Decodable {
        struct Message: Decodable { let content: String }
        let message: Message
    }
    static func main() async throws {
        let model = CommandLine.arguments.dropFirst().first ?? ModelProfile.essential.model
        let host = ProcessInfo.processInfo.environment["SLIPSTREAM_TEST_PORT"] ?? "11434"
        guard let port = UInt16(host) else { throw RuntimeError.message("Invalid port") }
        let endpoint = URL(string: "http://127.0.0.1:\(port)/api/chat")!
        func app(_ name: String, actions: [WorkspaceStep.Kind], roles: [WorkspaceStep.Kind] = [], front: Bool = false) -> InstalledTool {
            InstalledTool(id: name, name: name, bundleID: "test." + name,
                          location: URL(fileURLWithPath: "/Applications/" + name + ".app"),
                          pid: front ? 42 : nil, metadata: front ? "front" : "", actions: actions, defaults: roles)
        }
        let catalog = ToolCatalog([
            app("Mail", actions: [.open,.compose,.interact], roles: [.compose]),
            app("Google Chrome", actions: [.open,.focus,.hide,.quit,.interact,.search,.play,.visit], roles: [.search], front: true),
            app("JetBrains Rider", actions: [.open,.interact]),
            app("Notes", actions: [.open,.interact])
        ])
        let cases: [(String, [String])] = [
            ("Open Chrome", ["open Google Chrome","focus Google Chrome"]),
            ("Open Rider", ["open JetBrains Rider"]),
            ("Open YouTube in Chrome", ["visit Google Chrome"]),
            ("Play me a song", ["play Google Chrome"]),
            ("Play me a Swift tutorial", ["play Google Chrome"]),
            ("Search for juice vote", ["search Google Chrome"]),
            ("What's going on?", ["answer"]),
            ("Open your eyes", ["answer","clarify"]),
            ("Don't open Chrome", ["answer","clarify"]),
            ("I need to send an email", ["compose Mail"]),
            ("How do I quit Chrome?", ["answer"]),
            ("Open Notes then open Rider", ["open Notes,open JetBrains Rider"])
        ]
        var failures = 0
        for (phrase, wanted) in cases {
            let menu = RequestMenu(phrase, catalog: catalog)
            var request = URLRequest(url: endpoint, timeoutInterval: 90)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: menu.body(model: model))
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw RuntimeError.message(String(decoding: data.prefix(200), as: UTF8.self))
            }
            let result = try JSONDecoder().decode(Chat.self, from: data).message.content
            let resolved = try? menu.resolve(JSONDecoder().decode(RequestMenu.Response.self, from: Data(result.utf8)).steps)
            let actual: String
            switch resolved {
            case .execute(let steps):
                actual = steps.map { $0.kind.rawValue + " " + $0.app }.joined(separator: ",")
            case .conversation: actual = "answer"
            case .controls: actual = "current window"
            case .clarify: actual = "clarify"
            case nil: actual = "invalid"
            }
            let parsed = try? JSONDecoder().decode(RequestMenu.Response.self, from: Data(result.utf8))
            let passed = parsed?.steps.isEmpty == false && wanted.contains(actual)
            if !passed { failures += 1 }
            print(passed ? "PASS" : "MISS", phrase, "=>", actual, result.replacingOccurrences(of: "\n", with: ""))
        }
        print(model, cases.count - failures, "of", cases.count, "matched")
        if failures > 0 { exit(1) }
    }
}
