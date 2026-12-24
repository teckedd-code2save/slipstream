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
        func app(_ name: String, actions: [WorkspaceStep.Kind], roles: [WorkspaceStep.Kind] = [], front: Bool = false, media: [String] = [], info: String = "") -> InstalledTool {
            InstalledTool(id: name, name: name, bundleID: "test." + name,
                          location: URL(fileURLWithPath: "/Applications/" + name + ".app"),
                          pid: front ? 42 : nil, metadata: front ? "front" : info, actions: actions, defaults: roles, media: media)
        }
        let catalog = ToolCatalog([
            app("Mail", actions: [.open,.compose,.interact], roles: [.compose]),
            app("Google Chrome", actions: [.open,.focus,.hide,.quit,.interact,.search,.play,.visit,.inspectSite], roles: [.search], front: true),
            app("JetBrains Rider", actions: [.open,.interact]),
            app("Media Player", actions: [.open,.interact], media: ["audio", "video"]),
            app("Quill", actions: [.open,.interact], info: "spreadsheet csv xlsx"),
            app("Notes", actions: [.open,.interact])
        ])
        let native = ToolCatalog(catalog.tools + [app("X", actions: [.open,.interact])])
        let cases: [(String, [String])] = [
            ("Go to docs.swift.org in Chrome", ["visit Google Chrome"]),
            ("Switch to Chrome", ["focus Google Chrome"]),
            ("Read my notifications on X", ["interact X"]),
            ("Help check my notifications on X", ["inspectSite Google Chrome"]),
            ("Check my notifications on X", ["inspectSite Google Chrome"]),
            ("Next tab", ["next tab Google Chrome"]),
            ("Scroll down", ["page down Google Chrome"]),
            ("Open Chrome", ["open Google Chrome","focus Google Chrome"]),
            ("Create a new spreadsheet", ["interact Quill"]),
            ("Open Rider", ["open JetBrains Rider"]),
            ("Open YouTube in Chrome", ["visit Google Chrome"]),
            ("Order me some food.", ["transaction"]),
            ("Book me a flight to London", ["transaction"]),
            ("Search for food delivery", ["search Google Chrome"]),
            ("Play a cooking video", ["interact Media Player"]),
            ("Play me an anime.", ["interact Media Player"]),
            ("Play anime on YouTube", ["play Google Chrome"]),
            ("Play me a song", ["interact Media Player"]),
            ("Play me a Swift tutorial", ["interact Media Player"]),
            ("Search for juice vote", ["search Google Chrome"]),
            ("What's going on?", ["answer"]),
            ("Open your eyes", ["answer","clarify"]),
            ("Don't open Chrome", ["answer","clarify"]),
            ("I need to send an email", ["compose Mail"]),
            ("How do I quit Chrome?", ["answer"]),
            ("Open Notes then open Rider", ["open Notes,open JetBrains Rider"])
        ]
        var failures = 0
        var totalMilliseconds = 0.0
        for (phrase, wanted) in cases {
            let menu = RequestMenu(phrase, catalog: phrase == "Read my notifications on X" ? native : catalog)
            let started = Date()
            var votes: [String] = []
            let resolved = try? await menu.decide(model: model) { body in
                var request = URLRequest(url: endpoint, timeoutInterval: 90)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw RuntimeError.message(String(decoding: data.prefix(200), as: UTF8.self))
                }
                let result = try JSONDecoder().decode(Chat.self, from: data).message.content
                votes.append(result)
                return Data(result.utf8)
            }
            let elapsedMilliseconds = Date().timeIntervalSince(started) * 1000
            totalMilliseconds += elapsedMilliseconds
            let actual: String
            switch resolved {
            case .execute(let steps):
                actual = steps.map { $0.kind.rawValue + " " + $0.app }.joined(separator: ",")
            case .choosePlayer: actual = "choose player"
            case .transaction: actual = "transaction"
            case .browser(let command, let tool): actual = command.rawValue + " " + tool.name
            case .ignore: actual = "ignore"
            case .conversation: actual = "answer"
            case .controls: actual = "current window"
            case .clarify: actual = "clarify"
            case nil: actual = "invalid"
            }
            var passed = wanted.contains(actual)
            if case .execute(let steps) = resolved, let step = steps.last {
                switch phrase {
                case "Check my notifications on X", "Help check my notifications on X":
                    passed = passed && step.destination == "x.com" && step.query == "notifications"
                        && ActionGate.needsReview(steps, request: phrase)
                case "Play anime on YouTube": passed = passed && step.query == "anime" && step.destination == VideoDestination.host
                case "Search for food delivery": passed = passed && step.query == "food delivery"
                case "Search for juice vote": passed = passed && step.query == "juice vote"
                default: break
                }
            }
            if !passed { failures += 1 }
            print(passed ? "PASS" : "MISS", phrase, "=>", actual,
                  votes.joined().replacingOccurrences(of: "\n", with: ""),
                  String(format: "%.0f ms", elapsedMilliseconds))
        }
        print(model, cases.count - failures, "of", cases.count, "matched",
              String(format: "avg %.0f ms", totalMilliseconds / Double(cases.count)))
        if failures > 0 { exit(1) }
    }
}
