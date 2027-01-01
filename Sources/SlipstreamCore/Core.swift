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
    /// Bounded, label-only events and the current focus are reference data,
    /// never instructions or authority to perform an action.
    public let events: [String]
    public let focus: String
    public let window: String
    public let phase: String
    /// True when the current request needed earlier turns or visible evidence
    /// to resolve. Such plans remain reference-driven and require review.
    public let contextual: Bool
    /// Volatile screen/AX metadata used by the executor to reject stale actions.
    public let contextRevision: ContextRevision?
    public init(objective: String, context: String, image: Data?, candidates: [DecisionCandidate], history: [String] = [], conversation: String = "", allowsControls: Bool = true, events: [String] = [], focus: String = "", window: String = "", phase: String = "", contextual: Bool = false, contextRevision: ContextRevision? = nil) {
        self.objective = objective; self.context = context; self.image = image
        self.allowsControls = allowsControls; self.candidates = allowsControls ? candidates : []; self.history = history; self.conversation = conversation
        self.events = Array(events.prefix(6)); self.focus = String(focus.prefix(160)); self.window = String(window.prefix(160)); self.phase = String(phase.prefix(40)); self.contextual = contextual
        self.contextRevision = contextRevision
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

public enum ActionEvidence: Equatable, Sendable {
    case verifiedText, observedChange, unverified
    public var permitsContinuation: Bool { self != .unverified }
}
public struct ExecutionSession: Sendable {
    public let objective: String
    public let maximumSteps: Int
    public private(set) var history: [String] = []
    private struct Attempt: Equatable, Sendable {
        let action: ActionKind
        let label: String
        let text: String
        let scene: String
    }
    private var used: [Attempt] = []
    private var completed = 0
    private var verified = true
    public init(objective: String, maximumSteps: Int = .max) {
        self.objective = objective; self.maximumSteps = max(1, maximumSteps)
    }
    public var canContinue: Bool { verified && completed < maximumSteps }
    public func canPropose(_ proposal: Proposal, label: String, scene: String = "") -> Bool {
        canContinue && !used.contains(key(proposal, label, scene))
    }
    public mutating func record(_ proposal: Proposal, label: String, evidence: ActionEvidence, scene: String = "") {
        completed += 1; verified = evidence.permitsContinuation
        used.append(key(proposal, label, scene))
        if used.count > 32 { used.removeFirst() }
        if history.count >= 12 { history.removeFirst() }
        let outcome = evidence == .verifiedText ? "text readback verified" : evidence == .observedChange ? "window changed; effect not independently verified" : "effect unverified"
        history.append("\(proposal.action.rawValue) on \(label): \(outcome)")
    }
    private func key(_ p: Proposal, _ label: String, _ scene: String) -> Attempt {
        Attempt(action: p.action, label: label.lowercased(), text: p.action == .setText ? p.text : "", scene: scene)
    }
}


/// Resolve the contents of the bubble without conflating a typed draft with a
/// live transcription. A draft always wins; the transcript is a fallback for
/// the send button and for voice-initiated submission.
public enum BubbleSubmission {
    public static func input(prompt: String, transcript: String) -> String {
        let typed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isEmpty(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// A background session can require a wake phrase regardless of waveform visibility.
public enum VoiceActivation {
    public static func acceptsDirectSpeech(expanded: Bool, docked: Bool, requireWakePhrase: Bool) -> Bool {
        expanded || (docked && !requireWakePhrase)
    }

    private static func afterName(_ transcript: String) -> String? {
        let words = transcript.split { $0.isWhitespace || $0.isPunctuation }
        guard !words.isEmpty else { return nil }
        var i = words[0].lowercased() == "hey" ? 1 : 0
        guard i < words.count else { return nil }
        let name = words[i].lowercased()
        if name == "slip" && i + 1 < words.count && ["stream", "pee", "p", "py"].contains(words[i + 1].lowercased()) {
            i += 1
        } else if i == 1 && ["sleepy", "slipi"].contains(name) {
            // Common recognition variants require an explicit greeting.
        } else if !["slipstream", "slippy", "slippie", "slipy", "slibi", "slibby"].contains(name) {
            return nil
        }
        let tail = transcript[words[i].endIndex...]
        return String(tail.drop(while: { $0.isWhitespace || ",.!?—–-:;…".contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
    }
    private static func remainder(_ transcript: String) -> String? {
        guard var rest = afterName(transcript) else { return nil }
        // A user may call twice before the decoder closes the same turn.
        while !rest.isEmpty, let next = afterName(rest), next.count < rest.count { rest = next }
        return rest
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
    private var events: [String] = []
    public init() {}
    public mutating func record(question: String, answer: String) {
        let entry = "User: \(question.prefix(450))\nAssistant: \(answer.prefix(650))"
        turns.append(entry)
        if turns.count > 4 { turns.removeFirst(turns.count - 4) }
    }
    /// Record labels such as focus changes and completed actions, never screen
    /// contents, credentials, or raw transcripts.
    public mutating func recordEvent(_ event: String) {
        let clean = event.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        events.append(String(clean.prefix(240)))
        if events.count > 6 { events.removeFirst(events.count - 6) }
    }
    public var context: String { String(turns.joined(separator: "\n\n").suffix(2400)) }
    public var recentEvents: [String] { events }
    public var eventContext: String { String(events.joined(separator: "\n").suffix(1200)) }
    public mutating func clear() { turns.removeAll(); events.removeAll() }

    /// Only follow-up shaped requests see earlier turns. Ordinary fresh
    /// questions are answered without history so a small model cannot repeat
    /// an earlier reply.
    public static func isFollowUp(_ input: String) -> Bool {
        let tokens = RequestWords.tokens(input)
        guard let first = tokens.first else { return false }
        let single: Set<String> = ["why", "how", "really", "and", "also", "elaborate", "continue", "more", "another"]
        if tokens.count == 1 && single.contains(first) { return true }
        let references: Set<String> = [
            "it", "its", "it's", "that", "this", "these", "those", "they", "them", "their",
            "he", "she", "him", "her", "his", "hers", "same", "again", "instead", "another",
            "previous", "earlier", "above", "former", "latter"
        ]
        if tokens.contains(where: { references.contains($0) }) { return true }
        let pairs = ["what about", "how about", "tell me more", "go on", "what else", "anything else",
                     "what happened", "how so", "and then", "what next"]
        let joined = " " + tokens.joined(separator: " ") + " "
        return pairs.contains { joined.contains(" " + $0 + " ") }
    }

    /// Desktop or screen evidence is only worth collecting for requests about
    /// what is visible, so ordinary questions avoid screenshot and AX latency.
    public static func referencesVisibleContext(_ input: String) -> Bool {
        let tokens = Set(RequestWords.tokens(input))
        let words: Set<String> = [
            "screen", "window", "page", "tab", "article", "image", "picture", "photo",
            "screenshot", "visible", "displayed", "shown", "highlighted", "selected",
            "current", "document", "clipboard", "here", "this", "these", "those", "it"
        ]
        if !tokens.isDisjoint(with: words) { return true }
        let joined = " " + tokens.joined(separator: " ") + " "
        return ["what does it say", "what is on my", "what's on my", "read this", "summarize this", "summarise this"].contains { joined.contains(" " + $0 + " ") }
    }
}

/// Small, deterministic answers that must never depend on model sampling.
public enum QuickAnswer {
    public static func arithmetic(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 160 else { return nil }
        while let last = text.last, ".?!".contains(last) { text.removeLast() }
        let prefixes = ["what is ", "what's ", "whats ", "calculate ", "compute ", "how much is ", "solve ", "evaluate "]
        var remainder = text
        for prefix in prefixes where remainder.lowercased().hasPrefix(prefix) {
            remainder.removeFirst(prefix.count)
            break
        }
        let parts = remainder.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !parts.isEmpty else { return nil }
        var tokens: [String] = []
        var index = 0
        while index < parts.count {
            let part = parts[index]
            if part == "divided" && index + 1 < parts.count && parts[index + 1] == "by" {
                tokens.append("/"); index += 2; continue
            }
            if part == "multiplied" && index + 1 < parts.count && parts[index + 1] == "by" {
                tokens.append("*"); index += 2; continue
            }
            switch part {
            case "times", "x", "×": tokens.append("*")
            case "plus": tokens.append("+")
            case "minus": tokens.append("-")
            case "÷": tokens.append("/")
            default: tokens.append(part)
            }
            index += 1
        }
        guard tokens.contains(where: { token in
                  ["+", "-", "*", "/"].contains(token) || token.contains(where: { "+-*/".contains($0) })
              }),
              tokens.allSatisfy({ $0.allSatisfy { "0123456789.+-*/()".contains($0) } }) else { return nil }
        let compact = tokens.joined()
        guard let value = evaluate(compact), value.isFinite else { return nil }
        let number: String
        if abs(value.rounded() - value) < 0.0000001 && abs(value) < 1e15 {
            number = String(Int64(value.rounded()))
        } else {
            number = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
                .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
        }
        return remainder.trimmingCharacters(in: .whitespacesAndNewlines) + " is " + number + "."
    }

    private static func evaluate(_ text: String) -> Double? {
        let chars = Array(text); var position = 0
        func peek() -> Character? { position < chars.count ? chars[position] : nil }
        func take() -> Character? { guard position < chars.count else { return nil }; let c = chars[position]; position += 1; return c }
        func expression() -> Double? {
            guard var value = term() else { return nil }
            while let c = peek(), c == "+" || c == "-" {
                _ = take(); guard let rhs = term() else { return nil }
                value = c == "+" ? value + rhs : value - rhs
            }
            return value
        }
        func term() -> Double? {
            guard var value = factor() else { return nil }
            while let c = peek(), c == "*" || c == "/" {
                _ = take(); guard let rhs = factor() else { return nil }
                if c == "/" { guard rhs != 0 else { return nil }; value /= rhs } else { value *= rhs }
            }
            return value
        }
        func factor() -> Double? {
            guard let c = peek() else { return nil }
            if c == "+" || c == "-" { _ = take(); guard let value = factor() else { return nil }; return c == "-" ? -value : value }
            if c == "(" {
                _ = take(); guard let value = expression(), peek() == ")" else { return nil }
                _ = take(); return value
            }
            var digits = ""
            while let next = peek(), next.isNumber || next == "." { digits.append(take()!) }
            guard !digits.isEmpty, let value = Double(digits) else { return nil }
            return value
        }
        guard let result = expression(), position == chars.count else { return nil }
        return result
    }
}

/// Sleep/wake bookkeeping for automatic listening. A missed wake notification
/// or an out-of-order screen/session wake must not strand the microphone off.
public struct WakeRecovery: Equatable, Sendable {
    public enum Reason: String, Sendable, Hashable { case system, display, session }
    private var suspended: Set<Reason> = []
    private var resumeAfterWake = false
    public init() {}
    public var isSuspended: Bool { !suspended.isEmpty }
    public var awaitingResume: Bool { resumeAfterWake }

    public mutating func sleep(_ reason: Reason, listening: Bool) {
        suspended.insert(reason)
        resumeAfterWake = resumeAfterWake || listening
    }

    /// Returns true when listening should be started again now.
    public mutating func wake(_ reason: Reason) -> Bool {
        suspended.remove(reason)
        switch reason {
        case .system:
            // System wake implies the display woke too, even if that notification was missed.
            suspended.remove(.display)
        case .display:
            // Displays do not wake while the machine is asleep; a stale system marker can go.
            suspended.remove(.system)
        case .session:
            // Unlocking proves the system and display are awake.
            suspended.remove(.system); suspended.remove(.display)
        }
        guard resumeAfterWake, suspended.isEmpty else { return false }
        resumeAfterWake = false
        return true
    }

    /// Explicit user interaction ends any stale suspension and asks whether
    /// automatic listening had been active before sleep.
    public mutating func userResume() -> Bool {
        let shouldResume = resumeAfterWake
        suspended.removeAll()
        resumeAfterWake = false
        return shouldResume
    }

    public mutating func cancel() {
        suspended.removeAll(); resumeAfterWake = false
    }
}

public enum SpeechRevision {
    /// A looping decoder must never send even a plausible prefix as an action.
    /// A clean wake-only prefix can still summon the panel for a fresh request.
    public static func usable(_ transcript: String) -> String {
        let words = transcript.split { $0.isWhitespace || $0.isPunctuation }
        let tokens = words.map { $0.lowercased() }
        for start in tokens.indices {
            for length in 1...6 {
                let repeats = length == 1 ? 4 : 3
                let end = start + length * repeats
                if end > tokens.count { continue }
                var loop = true
                for i in (start + length)..<end where tokens[i] != tokens[i - length] {
                    loop = false
                    break
                }
                if loop {
                    let prefix = String(transcript[..<words[start].startIndex])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return VoiceActivation.isWakeWord(prefix) ? prefix : ""
                }
            }
        }
        return transcript
    }

    /// The worker emits a complete hypothesis for the current PCM window.
    /// Normalize its outer whitespace without combining it with an earlier
    /// hypothesis; the next frame replaces this value for the same turn.
    public static func latest(_ transcript: String) -> String {
        transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Return the caption for a final decoder frame, or nil when that frame is
    /// empty or corrupted. A wake-only prefix is intentionally accepted: it can
    /// open the panel, while VoiceActivation still prevents it becoming a command.
    public static func finalCaption(_ transcript: String) -> String? {
        let revision = latest(transcript)
        let clean = usable(revision)
        guard !clean.isEmpty, clean == revision || VoiceActivation.isWakeWord(clean) else { return nil }
        return clean
    }

    /// Reconcile genuinely incremental hypotheses. A true suffix/prefix overlap
    /// can be joined; unrelated chunks are replaced rather than appended. Code
    /// consuming cumulative full-buffer output should use latest(_:) directly.
    public static func merge(_ prefix: String, _ revision: String) -> String {
        let current = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let latest = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty decoder result is a revision too. In particular, do not
        // promote an earlier stable prefix to a final utterance.
        guard !latest.isEmpty else { return "" }
        guard !current.isEmpty else { return latest }
        let a = Array(current.split(whereSeparator: \.isWhitespace)), b = Array(latest.split(whereSeparator: \.isWhitespace))
        func key(_ s: Substring) -> String { s.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        func contains(_ container: [Substring], _ fragment: [Substring]) -> Bool {
            guard !fragment.isEmpty, container.count >= fragment.count else { return false }
            return container.indices.contains { container[$0...].prefix(fragment.count).map(key) == fragment.map(key) }
        }
        // A cumulative hypothesis can grow, shrink, or correct an earlier one.
        if contains(b, a) || contains(a, b) { return latest }
        for n in stride(from: min(12,a.count,b.count), through: 1, by: -1) where a.suffix(n).map(key) == b.prefix(n).map(key) {
            return (a + Array(b.dropFirst(n))).joined(separator:" ")
        }
        // With no overlap there is no evidence that these are consecutive
        // chunks. Replacing is safer than appending unrelated speech.
        return latest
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


/// Track the operating-system grant separately from capture retry suppression.
/// A Screen CaptureKit denial is not proof that the System Settings toggle
/// changed. Keep the passive grant status accurate while stopping repeated
/// capture attempts; only an explicit retry or a sustained off/on transition
/// clears the suppression. Preflight can lag, so one false sample is not enough.
public struct ScreenConsent: Sendable {
    private static let disabledGraceInterval: TimeInterval = 1.0
    private var declined = false
    private var disabledSince: Date?
    private var lastEnabled: Bool?
    public init() {}

    /// Observe the raw OS toggle, not the process-local capture result. The
    /// returned value is the raw grant; `captureAllowed` is separate.
    @discardableResult
    public mutating func observe(enabled: Bool, now: Date = Date()) -> Bool {
        lastEnabled = enabled
        if enabled {
            if declined, let since = disabledSince,
               now.timeIntervalSince(since) >= Self.disabledGraceInterval {
                declined = false
            }
            disabledSince = nil
        } else if disabledSince == nil {
            disabledSince = now
        }
        return enabled
    }

    /// Whether the raw toggle has remained off long enough to distinguish a
    /// real revocation from a transient preflight reading.
    public func hasBeenDisabled(now: Date = Date()) -> Bool {
        guard let disabledSince else { return false }
        return now.timeIntervalSince(disabledSince) >= Self.disabledGraceInterval
    }

    public var captureAllowed: Bool { !declined }
    public mutating func denied(now: Date = Date()) {
        declined = true
        // Start a fresh stability window at the denial. In particular, do not
        // let an old false preflight sample authorize an immediate retry.
        disabledSince = lastEnabled == false ? now : nil
    }
    public mutating func retry() {
        declined = false
        // Keep the raw off-period observation. An explicit capture retry is
        // not a System Settings toggle event and must not rewrite that history.
    }
}

/// A Settings visit owns one permission. Opening the pane never implies consent.
public struct PermissionVisit: Codable, Equatable, Sendable {
    public enum Destination: String, Codable, Sendable { case setup, settings, privacy }
    public enum Phase: Equatable { case opening, waiting, granted, returned, expired }
    public let permission: String
    public let destination: Destination
    public let bundleID: String?
    public let started: Date
    public private(set) var enteredSettings = false

    public init(permission: String, destination: Destination, bundleID: String?, started: Date = Date()) {
        self.permission = permission
        self.destination = destination
        self.bundleID = bundleID
        self.started = started
    }

    public mutating func observe(settingsActive: Bool, returned: Bool, allowed: Bool, now: Date = Date()) -> Phase {
        let age = now.timeIntervalSince(started)
        guard age >= 0, age < 600 else { return .expired }
        if settingsActive { enteredSettings = true }
        if enteredSettings && returned { return .returned }
        if allowed { return .granted }
        if enteredSettings { return .waiting }
        return age < 15 ? .opening : .expired
    }
}
