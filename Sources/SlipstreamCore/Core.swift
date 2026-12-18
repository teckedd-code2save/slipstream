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
