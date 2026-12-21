import Foundation

public enum IntentRoute: String, Codable, Sendable {
    case workspace, controls, conversation
    /// Explicit question and control forms take priority over a classifier guess.
    public static func resolve(_ input: String, prediction: Self?) -> Self {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.range(of: #"(?i)^(how (do|can|would|to|does)|what|why|where|when|who|explain|describe|summarize|tell me about|do not|don't|never)\b"#, options: .regularExpression) != nil {
            return .conversation
        }
        if text.range(of: #"(?i)^(?:please |can you |could you )?(?:click|press|replace|select|fill|type|go back|go forward)\b"#, options: .regularExpression) != nil {
            return .controls
        }
        return prediction ?? fallback(text)
    }
    public static func fallback(_ input: String) -> Self {
        let words = Set(input.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["click","press","type","edit","replace","select","fill"]) { return .controls }
        if !words.isDisjoint(with: ["launch","open","switch","quit","close","search","google","bring","hide","browser"]) { return .workspace }
        return .conversation
    }
}

public struct WorkspaceStep: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case open, focus, hide, quit, search }
    public let kind: Kind
    public let app: String
    public let query: String
    public init(_ kind: Kind, app: String, query: String = "") {
        self.kind = kind; self.app = app; self.query = query
    }
    public var summary: String {
        if kind == .search { return "Search Google in \(app) for “\(query)”" }
        return "\(kind.rawValue.capitalized) \(app)"
    }
    public var searchURL: URL? {
        guard kind == .search, !query.isEmpty else { return nil }
        var url = URLComponents(string: "https://www.google.com/search")
        url?.queryItems = [URLQueryItem(name: "q", value: query)]
        let encoded = url?.percentEncodedQuery
        url?.percentEncodedQuery = encoded?.replacingOccurrences(of: "+", with: "%2B")
        return url?.url
    }
}

public enum GateResult: Equatable, Sendable { case allow, confirm, block(String) }

public enum ActionGate {
    public static func workspace(_ steps: [WorkspaceStep], inferred: Bool) -> GateResult {
        guard (1...8).contains(steps.count) else { return .block("Use one to eight desktop steps.") }
        var review = inferred
        for step in steps {
            let name = step.app.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name == step.app, name.count <= 100, name != ".", name != "..",
                  name.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/:\\;|$<>"))) == nil,
                  !["slipstream","loginwindow","systemuiserver","windowserver"].contains(name.lowercased()) else {
                return .block("Choose an application by its name.")
            }
            if step.kind == .search {
                guard !step.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      step.query.utf8.count <= 1500, step.query.rangeOfCharacter(from: .controlCharacters) == nil,
                      step.searchURL != nil else { return .block("Provide a short, single-line web search.") }
                if step.query.range(of: #"(?i)(password|passcode|secret|private key|api[ _-]?key|token|bearer |sk-|ghp_)"#, options: .regularExpression) != nil {
                    return .block("Remove sensitive information before searching the web.")
                }
            } else if !step.query.isEmpty { return .block("Unexpected arguments for an application action.") }
            if step.kind == .quit { review = true }
        }
        return review ? .confirm : .allow
    }
    public static func control(_ proposal: Proposal, label: String, objective: String) -> GateResult {
        guard proposal.action != .answer else { return .allow }
        let name = label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if name.range(of: #"(?i)\b(password|passcode|one.time.code|security.code|private.key|unlock|erase|purchase|pay now|transfer funds)\b"#, options: .regularExpression) != nil {
            return .block("This control requires manual interaction.")
        }
        let direct = objective.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        if proposal.action == .press, ["back","forward","next tab","previous tab","zoom in","zoom out"].contains(name),
           ["click " + name,"press " + name,"go " + name].contains(direct) { return .allow }
        return .confirm
    }
}

public enum WorkspacePlan {
    public static let browsers = ["chrome","google chrome","firefox","safari","edge","microsoft edge","brave","brave browser","arc","browser","my browser","default browser","a browser","the browser"]
    public static func parse(_ input: String) -> [WorkspaceStep]? {
        let phrase = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty, phrase.count <= 4000, !phrase.contains("\n") else { return nil }
        let split = phrase.replacingOccurrences(of: #"(?i)(?:,\s*(?:and\s+)?(?:then\s+)?|\s+(?:and then|then|and)\s+)(?=(?:open|launch|switch to|focus|hide|close|quit|search|google)\s)"#, with: "\n", options: .regularExpression)
        let parts = split.components(separatedBy: "\n")
        guard (1...8).contains(parts.count) else { return nil }
        var result: [WorkspaceStep] = []
        var browser = "default browser"
        for part in parts {
            var value = part.trimmingCharacters(in: .whitespacesAndNewlines)
            for prefix in ["please ", "can you ", "could you ", "please "] where value.lowercased().hasPrefix(prefix) {
                value = String(value.dropFirst(prefix.count))
            }
            let lower = value.lowercased()
            if let prefix = ["search the web for ","search google for ","search for ","google ","search "].first(where: { lower.hasPrefix($0) }) {
                var query = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if query.last == "." { query.removeLast() }
                for name in browsers.sorted(by: { $0.count > $1.count }) where query.lowercased().hasSuffix(" in " + name) {
                    browser = name; query = String(query.dropLast(4 + name.count)); break
                }
                guard !query.isEmpty, query.range(of: #"(?i)\b(then|and|,)\s+(click|type|press|replace|fill|select|send)\b"#, options: .regularExpression) == nil else { return nil }
                if let prior = result.last, prior.kind == .open, prior.app.lowercased() == browser { result.removeLast() }
                result.append(.init(.search, app: browser, query: query))
                continue
            }
            let verbs: [(String, WorkspaceStep.Kind)] = [("open ",.open),("launch ",.open),("switch to ",.focus),("focus ",.focus),("hide ",.hide),("quit ",.quit),("close ",.quit)]
            guard let (prefix, kind) = verbs.first(where: { lower.hasPrefix($0.0) }) else { return nil }
            let name = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
            guard !name.isEmpty, !name.contains("\""), name.split(separator: " ").count <= 8,
                  name.range(of: #"(?i)\b(and|then|with|from|into|for|in|on|my project|the file|this window|this tab)\b"#, options: .regularExpression) == nil else { return nil }
            if browsers.contains(name.lowercased()) { browser = name.lowercased() }
            result.append(.init(kind, app: name))
        }
        return result
    }
}

/// The second stage is resolved only after the expected application gains focus.
/// A search handoff cannot serve as evidence that a browser page has loaded.
public struct ControlHandoff: Equatable, Sendable {
    public let steps: [WorkspaceStep]
    public let objective: String
    public static func parse(_ input: String) -> Self? {
        guard input.count <= 4000,
              let boundary = input.range(of: #"(?i)(?:,\s*(?:then\s+)?|\s+(?:and then|then|and)\s+)(?=(click|press|replace text in|select|fill|type)\s)"#, options: .regularExpression),
              let steps = WorkspacePlan.parse(String(input[..<boundary.lowerBound])),
              steps.count < 8, let last = steps.last, last.kind == .open || last.kind == .focus,
              steps.allSatisfy({ $0.kind == .open || $0.kind == .focus }) else { return nil }
        return Self(steps: steps, objective: String(input[boundary.upperBound...]))
    }
}

public enum ControlResolver {
    /// Prefer a unique, named control to a model guess. Never choose between duplicates.
    public static func match(_ input: String, candidates: [DecisionCandidate]) throws -> Proposal? {
        let command = input.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
        guard let prefix = ["click ","press ","go "].first(where: { command.lowercased().hasPrefix($0) }) else { return nil }
        let name = String(command.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        if prefix == "go " && !["back","forward"].contains(name.lowercased()) { return nil }
        let matches = candidates.filter { $0.kind == .press && $0.label.caseInsensitiveCompare(name) == .orderedSame }
        if matches.count > 1 { throw RuntimeError.message("Several controls match \(name). Please choose a more specific target.") }
        return matches.first.map { Proposal(action: .press, target: $0.id, text: "Use the named control") }
    }
}
