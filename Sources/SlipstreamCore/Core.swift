import Foundation

public struct ModelProfile: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let model: String
    public let vision: Bool
    public let diskGB: Double
    public let minimumRAM: Int
    public static let essential = Self(id: "essential", name: "Essential", model: "qwen2.5:1.5b", vision: false, diskGB: 1.0, minimumRAM: 4)
    public static let everyday = Self(id: "everyday", name: "Everyday", model: "qwen2.5vl:3b", vision: true, diskGB: 3.2, minimumRAM: 8)
    public static let advanced = Self(id: "advanced", name: "Advanced", model: "qwen2.5vl:7b", vision: true, diskGB: 6.0, minimumRAM: 16)
    public static let router = Self(id: "router", name: "Decision", model: "qwen2.5:0.5b", vision: false, diskGB: 0.4, minimumRAM: 4)
    public static let all = [essential, everyday, advanced]
    public static func recommended(ramGB: Int, freeGB: Double, appleSilicon: Bool) -> Self? {
        all.reversed().first { profile in
            profile.minimumRAM <= ramGB && profile.diskGB + 2 <= freeGB &&
            (appleSilicon || profile == .essential) &&
            (profile != .advanced || ramGB >= 24)
        }
    }
    public func supported(ramGB: Int, freeGB: Double) -> Bool {
        ramGB >= minimumRAM && freeGB >= diskGB + 2
    }
}

public struct PullEvent: Decodable, Equatable {
    public let status: String?
    public let digest: String?
    public let total: Int64?
    public let completed: Int64?
    public let error: String?
    public var fraction: Double? {
        guard let total, total > 0, let completed else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }
}

public enum ActionKind: String, Codable, Sendable { case answer, press, setText }
public struct Proposal: Codable, Equatable, Sendable {
    public let action: ActionKind
    public let target: Int?
    public let text: String
    public init(action: ActionKind, target: Int?, text: String) {
        self.action = action; self.target = target; self.text = text
    }
    public func validate(allowed: [Int: ActionKind]) -> Bool {
        switch action {
        case .answer: return target == nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .press: return target.flatMap { allowed[$0] } == .press
        case .setText: return target.flatMap { allowed[$0] } == .setText && !text.isEmpty && text.utf8.count <= 4000
        }
    }
}
public enum RuntimeError: LocalizedError {
    case message(String)
    public var errorDescription: String? { if case .message(let value) = self { return value }; return nil }
}

/// The execution engine consumes typed decisions, not model-specific output.
public struct DecisionCandidate: Equatable, Sendable {
    public let id: Int
    public let kind: ActionKind
    public let label: String
    public init(id: Int, kind: ActionKind, label: String) {
        self.id = id; self.kind = kind; self.label = label
    }
}
public struct DecisionRequest: Sendable {
    public let objective: String
    public let context: String
    public let image: Data?
    public let candidates: [DecisionCandidate]
    public let history: [String]
    public let conversation: String
    public let allowsControls: Bool
    public init(objective: String, context: String, image: Data?, candidates: [DecisionCandidate], history: [String] = [], conversation: String = "", allowsControls: Bool = true) {
        self.objective = objective; self.context = context; self.image = image
        self.allowsControls = allowsControls; self.candidates = allowsControls ? candidates : []; self.history = history; self.conversation = conversation
    }
    public func validated(_ proposal: Proposal) -> Bool {
        guard allowsControls || proposal.action == .answer else { return false }
        var allowed: [Int: ActionKind] = [:]
        for c in candidates {
            guard c.kind != .answer, allowed[c.id] == nil else { return false }
            allowed[c.id] = c.kind
        }
        return proposal.validate(allowed: allowed)
    }
}
@MainActor public protocol DecisionProvider {
    func decide(_ request: DecisionRequest) async throws -> Proposal
}

/// Exact, narrow commands work without inference or a downloaded model.
public enum NativeCommand: Equatable, Sendable {
    case openApplication(String)
    case press(String)
    case replaceText(label: String, text: String)
    public static func parse(_ input: String) -> Self? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let appCommand = lower.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        let apps = ["safari": "com.apple.Safari", "finder": "com.apple.finder",
                    "calculator": "com.apple.calculator", "textedit": "com.apple.TextEdit",
                    "notes": "com.apple.Notes", "calendar": "com.apple.iCal",
                    "mail": "com.apple.mail", "messages": "com.apple.MobileSMS", "maps": "com.apple.Maps",
                    "photos": "com.apple.Photos", "reminders": "com.apple.reminders", "music": "com.apple.Music",
                    "contacts": "com.apple.AddressBook", "preview": "com.apple.Preview", "system settings": "com.apple.systempreferences"]
        if appCommand.hasPrefix("open "), let app = apps[String(appCommand.dropFirst(5))] { return .openApplication(app) }
        if lower.hasPrefix("press "), let label = quoted(String(trimmed.dropFirst(6))) { return .press(label) }
        if lower.hasPrefix("replace text in "), let range = trimmed.range(of: " with ", options: [.caseInsensitive]),
           range.lowerBound >= trimmed.index(trimmed.startIndex, offsetBy: 16),
           let label = quoted(String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 16)..<range.lowerBound])),
           let value = quoted(String(trimmed[range.upperBound...])), value.utf8.count <= 4000 {
            return .replaceText(label: label, text: value)
        }
        return nil
    }
    private static func quoted(_ value: String) -> String? {
        guard value.count >= 3, value.first == "\"", value.last == "\"" else { return nil }
        let body = String(value.dropFirst().dropLast())
        guard !body.contains("\""), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return body
    }
    public func proposal(candidates: [DecisionCandidate]) -> Proposal? {
        let label: String, kind: ActionKind, text: String
        switch self {
        case .openApplication: return nil
        case .press(let name): label = name; kind = .press; text = "Explicit native command"
        case .replaceText(let name, let value): label = name; kind = .setText; text = value
        }
        let matches = candidates.filter { $0.kind == kind && $0.label.caseInsensitiveCompare(label) == .orderedSame }
        guard matches.count == 1 else { return nil }
        return Proposal(action: kind, target: matches[0].id, text: text)
    }
}
public enum ActionEvidence: Equatable, Sendable {
    case verifiedText, observedChange, unverified
    public var permitsContinuation: Bool { self != .unverified }
}
public struct ExecutionSession: Sendable {
    public let objective: String
    public let maximumSteps: Int
    public private(set) var history: [String] = []
    private var used: [String] = []
    private var completed = 0
    private var verified = true
    public init(objective: String, maximumSteps: Int = .max) {
        self.objective = objective; self.maximumSteps = max(1, maximumSteps)
    }
    public var canContinue: Bool { verified && completed < maximumSteps }
    public func canPropose(_ proposal: Proposal, label: String, scene: String = "") -> Bool {
        canContinue && !used.contains(signature(proposal, label) + "|" + String(scene.hashValue))
    }
    public mutating func record(_ proposal: Proposal, label: String, evidence: ActionEvidence, scene: String = "") {
        completed += 1; verified = evidence.permitsContinuation
        used.append(signature(proposal, label) + "|" + String(scene.hashValue))
        if used.count > 32 { used.removeFirst() }
        if history.count >= 12 { history.removeFirst() }
        let outcome = evidence == .verifiedText ? "text readback verified" : evidence == .observedChange ? "window changed; effect not independently verified" : "effect unverified"
        history.append("\(proposal.action.rawValue) on \(label): \(outcome)")
    }
    private func signature(_ p: Proposal, _ label: String) -> String {
        "\(p.action.rawValue)|\(label.lowercased())|\(p.action == .setText ? p.text : "")"
    }
}


/// Background speech is addressed explicitly; visible voice sessions are conversational.
public enum VoiceActivation {
    private static func remainder(_ transcript: String) -> String? {
        let words = transcript.split { $0.isWhitespace || $0.isPunctuation }
        guard !words.isEmpty else { return nil }
        var i = words[0].lowercased() == "hey" ? 1 : 0
        guard i < words.count else { return nil }
        let name = words[i].lowercased()
        if name == "slip" && i + 1 < words.count && ["stream", "pee", "p", "py"].contains(words[i + 1].lowercased()) {
            i += 1
        } else if i == 1 && ["sleepy", "slipi"].contains(name) {
            // Common recognition variants require an explicit greeting.
        } else if !["slipstream", "slippy", "slippie", "slipy"].contains(name) {
            return nil
        }
        let tail = transcript[words[i].endIndex...]
        return String(tail.drop(while: { $0.isWhitespace || ",.!?—–-:;…".contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
    }
    public static func isWakeWord(_ transcript: String) -> Bool { remainder(transcript) == "" }
    public static func command(from transcript: String) -> String? {
        guard let value = remainder(transcript), !value.isEmpty else { return nil }
        return value
    }
}

/// Volatile context only. Never persists desktop screenshots, transcripts or history.
public struct ConversationMemory {
    private var turns: [String] = []
    public init() {}
    public mutating func record(question: String, answer: String) {
        let entry = "User: \(question.prefix(450))\nAssistant: \(answer.prefix(650))"
        turns.append(entry)
        if turns.count > 4 { turns.removeFirst(turns.count - 4) }
    }
    public var context: String { String(turns.joined(separator: "\n\n").suffix(2400)) }
    public mutating func clear() { turns.removeAll() }
}

public enum SpeechRevision {
    public static func merge(_ prefix: String, _ revision: String) -> String {
        let a = prefix.split(whereSeparator: \.isWhitespace), b = revision.split(whereSeparator: \.isWhitespace)
        func key(_ s: Substring) -> String { s.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        for n in stride(from: min(12,a.count,b.count), through: 1, by: -1) where a.suffix(n).map(key) == b.prefix(n).map(key) {
            return (a + Array(b.dropFirst(n))).joined(separator:" ")
        }
        return (a + b).joined(separator:" ")
    }
}

public enum WindowContextPreference {
    public static func read(_ defaults: UserDefaults) -> Bool {
        (defaults.object(forKey: "windowContext") as? Bool)
            ?? (defaults.object(forKey: "voiceWindowContext") as? Bool) ?? true
    }
}

public enum LaunchListening {
    public static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: "listenOnLaunch") as? Bool ?? true
    }

    public static func shouldStart(enabled: Bool, ready: Bool, microphoneEnabled: Bool,
                                   authorized: Bool, alreadyListening: Bool) -> Bool {
        enabled && ready && microphoneEnabled && authorized && !alreadyListening
    }
}
