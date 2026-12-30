import Foundation

public struct PlannedStep: Decodable, Sendable {
    public let kind: WorkspaceStep.Kind
    public let toolID: String
    public let query: String
    public let destination: String?
    public init(kind: WorkspaceStep.Kind, toolID: String, query: String, destination: String? = nil) {
        self.kind = kind
        self.toolID = toolID
        self.query = query
        self.destination = destination
    }
}

public struct WorkspaceStep: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case open, focus, hide, quit, search, compose, interact, play, visit, inspectSite }
    public let kind: Kind
    public let tool: InstalledTool
    public let query: String
    public let destination: String?
    public init(kind: Kind, tool: InstalledTool, query: String, destination: String? = nil) {
        self.kind = kind
        self.tool = tool
        self.query = query
        self.destination = destination
    }
    public var app: String { tool.name }
    public var summary: String {
        if kind == .inspectSite { return "Read “" + query + "” on https://" + (destination ?? "") + " in " + app }
        if kind == .visit { return "Open " + (destination ?? "") + " in " + app }
        if kind == .play { return "Find a video in " + app + (query.isEmpty ? "" : " · " + query) }
        if kind == .compose { return "Open a blank draft in \(app)" }
        if kind == .interact { return "Open \(app) and inspect its controls" }
        if kind == .search { return "Search Google in \(app) for “\(query)”" }
        return "\(kind.rawValue.capitalized) \(app)"
    }
    public var searchURL: URL? {
        if kind == .visit || kind == .inspectSite { return destination.flatMap(WebOrigin.url) }
        if kind == .play { return destination == VideoDestination.host ? VideoDestination.results(query) : nil }
        guard kind == .search, !query.isEmpty else { return nil }
        var url = URLComponents(string: "https://www.google.com/search")
        url?.queryItems = [URLQueryItem(name: "q", value: query)]
        let encoded = url?.percentEncodedQuery
        url?.percentEncodedQuery = encoded?.replacingOccurrences(of: "+", with: "%2B")
        return url?.url
    }
}

/// A directly requested or reviewed HTTPS origin. No
/// credentials, paths, query parameters, IP literals or alternate schemes.
enum WebOrigin {
    static func url(_ host: String) -> URL? {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count > 1, let suffix = labels.last,
              suffix.count >= 2, suffix.allSatisfy({ $0.isASCII && $0.isLetter }),
              !["local", "localhost", "internal"].contains(suffix.lowercased()),
              labels.allSatisfy({ label in
                  (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                  label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        return URL(string: "https://" + host + "/")
    }
}

public enum SiteSection {
    public static func matches(_ url: URL, host: String, section: String? = nil) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let domain = url.host?.lowercased(), domain == host || domain == "www." + host else { return false }
        guard let section else { return true }
        let path = RequestWords.tokens(url.lastPathComponent)
        return !path.isEmpty && path == RequestWords.tokens(section)
    }
}

/// Web playback adapter. The browser is discovered from Launch Services.
/// Only accept a video from the exact results document we opened.
public enum VideoDestination {
    public static let host = "www.youtube.com"
    public static func matchesName(_ name: String) -> Bool {
        ["youtube", "you tube", host, "youtube.com"].contains(name.lowercased())
    }
    public static func supports(_ request: String) -> Bool {
        Phrases.contains(request, ["youtube", "you tube"])
    }
    public static func results(_ query: String) -> URL? {
        var parts = URLComponents(string: "https://www.youtube.com/results")
        parts?.queryItems = [URLQueryItem(name: "search_query", value: query.isEmpty ? "video" : query)]
        let encoded = parts?.percentEncodedQuery
        parts?.percentEncodedQuery = encoded?.replacingOccurrences(of: "+", with: "%2B")
        return parts?.url
    }
    public static func isResults(_ url: URL, for query: String) -> Bool {
        guard trusted(url), url.path == "/results" else { return false }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let raw = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        var params = URLComponents()
        params.percentEncodedQuery = raw
        return params.queryItems?.first(where: { $0.name == "search_query" })?.value == (query.isEmpty ? "video" : query)
    }
    private static func trusted(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil &&
            ["www.youtube.com", "youtube.com"].contains(url.host?.lowercased() ?? "")
    }
    public enum PlayerState: Equatable, Sendable { case playing, paused }
    public static func playerState(document: URL, expected: URL, button: String) -> PlayerState? {
        guard let video = watch(document), video == expected else { return nil }
        switch button.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "play (k)", "play": return .paused
        case "pause (k)", "pause": return .playing
        default: return nil
        }
    }

    public static func watch(_ url: URL) -> URL? {
        guard trusted(url), url.path == "/watch",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value,
              id.count == 11, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=" + id)
    }
}

public enum GateResult: Equatable, Sendable { case allow, confirm, block(String) }

public enum ActionGate {
    public static func needsReview(_ steps: [WorkspaceStep], request: String) -> Bool {
        steps.contains { step in
            switch step.kind {
            case .inspectSite:
                guard let host = step.destination else { return true }
                return !request.lowercased().split(whereSeparator: \.isWhitespace).contains {
                    $0.trimmingCharacters(in: .punctuationCharacters) == host
                }
            case .quit, .hide:
                // Naming an app in a question is insufficient authority to close it.
                // This restricts unattended execution only. It never selects a tool.
                var words = RequestWords.tokens(request)
                if words.first == "please" { words.removeFirst() }
                if words.last == "please" { words.removeLast() }
                let name = RequestWords.tokens(step.app)
                guard let first = words.first, words.count > 1,
                      first == step.kind.rawValue || (step.kind == .quit && first == "close") else { return true }
                let target = words.dropFirst()
                return !name.suffix(target.count).elementsEqual(target)
            case .search, .play:
                if step.kind == .play && step.query.isEmpty { return false }
                return request.range(of: step.query, options: .caseInsensitive) == nil
            default: return false
            }
        }
    }
    public static func workspace(_ steps: [WorkspaceStep], inferred: Bool) -> GateResult {
        guard !steps.isEmpty else { return .block("No desktop steps were supplied.") }
        let review = inferred
        for step in steps {
            guard step.tool.actions.contains(step.kind), !step.app.isEmpty else {
                return .block("Unavailable app action.")
            }
            if step.kind == .inspectSite {
                guard steps.count == 1, step.searchURL != nil, !step.query.isEmpty, step.query.count <= 64,
                      step.query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }) else {
                    return .block("Missing website or section.")
                }
                continue
            }
            if step.kind == .visit || step.kind == .play {
                guard step.destination != nil, step.searchURL != nil,
                      step.kind == .play || step.query.isEmpty else { return .block("Invalid website address.") }
                if step.kind == .visit || step.query.isEmpty { continue }
            } else if step.destination != nil { return .block("Unexpected website destination.") }
            if step.kind == .search || step.kind == .play {
                guard !step.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      step.query.utf8.count <= 1500, step.query.rangeOfCharacter(from: .controlCharacters) == nil,
                      step.searchURL != nil else { return .block("Provide a short, single-line web search.") }
                if SecretFilter.blocks(step.query) {
                    return .block("Remove sensitive information before searching the web.")
                }
            } else if !step.query.isEmpty { return .block("Unexpected arguments for an application action.") }
        }
        return review ? .confirm : .allow
    }
    public static func control(_ proposal: Proposal, label: String, objective: String, trusted: Bool = false, booking: Bool = false) -> GateResult {
        guard proposal.action != .answer else { return .allow }
        let name = label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // Credential fields remain manual. Other consequential controls are
        // reviewable rather than blocked merely because their labels contain
        // action words such as delete, send, purchase, or quit.
        if Phrases.contains(name, ["password","passcode","one time code","security code","private key"]) {
            return .block("This control requires manual interaction.")
        }
        if Phrases.contains(name, ["unlock","erase","delete","remove","purchase","pay now","transfer funds","send","submit","order","buy","quit","close"]) {
            return .confirm
        }
        let finalBookingControl = Phrases.contains(name, [
            "book", "reserve", "confirm", "submit", "schedule", "checkout", "pay", "purchase",
            "order", "buy", "send", "sign", "approve", "accept", "complete booking", "place order"
        ])
        if booking && finalBookingControl { return .confirm }
        if booking && trusted {
            // An explicit reservation authorizes navigation and selection, but
            // never the final transaction. Routine form values must be present
            // in the spoken request rather than invented by the model.
            if proposal.action == .press, Phrases.contains(name, [
                "next", "back", "previous", "search", "available", "appointment", "appointments",
                "service", "services", "date", "dates", "time", "times", "calendar", "select", "choose"
            ]) { return .allow }
            if proposal.action == .setText, containsExactText(proposal.text, in: objective) { return .allow }
        }
        let direct = objective.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        if proposal.action == .press, ["back","forward","next tab","previous tab","zoom in","zoom out"].contains(name),
           ["click " + name,"press " + name,"go " + name].contains(direct) { return .allow }
        // Once control permission is granted, an explicit command that names
        // the actual control is authorization for a low-risk action. Do not
        // add a second approval prompt to every routine command.
        if trusted && explicitlyNamesControl(proposal, label: label, objective: objective) { return .allow }
        return .confirm
    }

    private static func containsExactText(_ text: String, in objective: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 4000, !SecretFilter.blocks(value) else { return false }
        guard let range = objective.range(of: value, options: .caseInsensitive) else { return false }
        let before = objective[..<range.lowerBound].last
        let after = objective[range.upperBound...].first
        return before?.isLetter != true && after?.isLetter != true
    }

    private static func explicitlyNamesControl(_ proposal: Proposal, label: String, objective: String) -> Bool {
        guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              Phrases.contains(objective, [label]) else { return false }
        if proposal.action == .press {
            return ["click", "press", "tap", "select"].contains {
                Phrases.contains(objective, [$0])
            }
        }
        guard proposal.action == .setText,
              ["replace", "set", "type", "enter", "fill"].contains(where: { Phrases.contains(objective, [$0]) }),
              let range = objective.range(of: proposal.text, options: .caseInsensitive) else { return false }
        // The model may not substitute different text for an explicit request.
        let before = objective[..<range.lowerBound].last
        let after = objective[range.upperBound...].first
        return before?.isLetter != true && after?.isLetter != true
    }
}

private enum SecretFilter {
    // Multi-word indicators are matched on word boundaries; opaque credentials
    // use shapes so ordinary words such as "token ring" or "secret garden" pass.
    private static let phrases = [
        "password", "passcode", "passphrase", "private key", "api key", "apikey", "api_key",
        "api token", "access token", "auth token", "bearer token", "refresh token", "session token",
        "access key", "secret key", "client secret", "secret_access_key", "aws_secret",
        "seed phrase", "recovery phrase", "mnemonic", "credit card", "card number", "cvv", "cvc",
        "ssn", "social security", "one time code", "authorization:", "bearer ", "session cookie"
    ]
    static func blocks(_ query: String) -> Bool {
        if Phrases.contains(query, phrases) { return true }
        let lower = query.lowercased()
        let prefixes = ["sk-", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "xoxb-",
                        "xoxa-", "xoxp-", "xoxr-", "xoxs-", "sk_live_", "rk_live_"]
        if lower.contains("-----begin") || prefixes.contains(where: { lower.contains($0) }) { return true }
        let parts = lower.split { !$0.isLetter && !$0.isNumber && !"-_.".contains($0) }
        for part in parts {
            if part.count >= 20 && (part.hasPrefix("akia") || part.hasPrefix("asia")) { return true }
            if part.count >= 24 && part.hasPrefix("aiza") { return true }
            if part.hasPrefix("eyj"), part.count > 18, part.contains(".") { return true }
        }
        return false
    }
}

private enum Phrases {
    static func words(_ input: String) -> [Substring] {
        input.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }
    }
    static func contains(_ input: String, _ patterns: [String]) -> Bool {
        let tokens = words(input)
        return patterns.contains { pattern in
            let part = words(pattern)
            return tokens.indices.contains { tokens[$0...].starts(with: part) }
        }
    }
}
