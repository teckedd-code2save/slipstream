import Foundation

/// The platform identifies an adapter; it does not select a model or grant access.
public enum AgentPlatform: String, Codable, Sendable, Hashable {
    case macOS, windows, linux, android, iOS
}

/// Actions an adapter may expose. Answers and clarification are routes, not
/// executable actions, so a plan cannot accidentally mix a reply with a tool call.
public enum AgentActionKind: String, Codable, Sendable, Hashable {
    case open, focus, quit, browse, inspect, press, setText
}

public enum AgentControlKind: String, Codable, Sendable, Hashable {
    case press, setText
}

/// Optional input and perception adapters. These are platform capabilities,
/// not permissions and not requirements for every agent deployment.
public enum AgentCapability: String, Codable, Sendable, Hashable {
    case voice, screen, ocr, accessibility
}

/// A platform-neutral description of a discovered tool. Paths, bundle IDs and
/// other platform-specific handles stay inside the executor.
public struct AgentTool: Equatable, Sendable {
    public let id: String
    public let name: String
    public let capabilities: Set<AgentActionKind>
    public let metadata: String

    public init(id: String, name: String, capabilities: Set<AgentActionKind>, metadata: String = "") {
        self.id = id
        self.name = String(name.prefix(120))
        self.capabilities = capabilities
        self.metadata = String(metadata.prefix(500))
    }
}

/// A target from the same snapshot used to validate a plan. IDs are snapshot
/// scoped and must be resolved again by the executor before use.
public struct AgentControl: Equatable, Sendable {
    public let id: Int
    public let kind: AgentControlKind
    public let label: String

    public init(id: Int, kind: AgentControlKind, label: String) {
        self.id = id
        self.kind = kind
        self.label = String(label.prefix(240))
    }
}

/// Request data and reference context. Conversation and screen content are
/// data only; they never grant permission to perform an action.
public struct AgentContext: Sendable {
    public static let maximumObjectiveBytes = 2000
    public let objective: String
    public let conversation: String
    public let visibleText: String
    public let image: Data?
    public let controls: [AgentControl]
    public let allowsControls: Bool
    /// True when earlier turns or visible evidence were needed to resolve the request.
    public let contextual: Bool

    public init(objective: String = "", conversation: String = "", visibleText: String = "",
                image: Data? = nil, controls: [AgentControl] = [], allowsControls: Bool = true,
                contextual: Bool = false) {
        self.objective = objective
        self.conversation = String(conversation.suffix(2400))
        self.visibleText = String(visibleText.prefix(4000))
        self.image = image
        self.allowsControls = allowsControls
        self.contextual = contextual
        self.controls = allowsControls ? Array(controls.prefix(64)) : []
    }
}

/// A model-proposed action. Authority-bearing strings are not truncated: the
/// validator rejects overlong values instead of silently changing their meaning.
public struct AgentAction: Equatable, Hashable, Sendable {
    public let kind: AgentActionKind
    public let toolID: String?
    public let targetID: Int?
    public let text: String
    public let destination: String?

    public init(kind: AgentActionKind, toolID: String? = nil, targetID: Int? = nil,
                text: String = "", destination: String? = nil) {
        self.kind = kind
        self.toolID = toolID
        self.targetID = targetID
        self.text = text
        self.destination = destination
    }
}

public struct AgentPlan: Equatable, Sendable {
    public static let maximumActions = 16
    public let actions: [AgentAction]
    public let reason: String
    /// Overflow is marked and rejected by validation; it is never silently executed.
    public let truncated: Bool

    public init(actions: [AgentAction], reason: String = "") {
        self.actions = Array(actions.prefix(Self.maximumActions))
        self.reason = String(reason.prefix(240))
        self.truncated = actions.count > Self.maximumActions
    }
}

/// Routing is separate from planning. A router can answer or clarify without
/// discovering tools; a plan route asks the planner for an executable plan.
public enum AgentRoute: Equatable, Sendable {
    case answer(String)
    case clarify(String)
    case plan
}

/// Approval is supplied by the runtime caller/policy, never by model output.
public enum AgentApproval: Equatable, Sendable {
    case notRequired, required, granted, denied
}

/// Reuses the core execution evidence semantics: an unverified effect must not
/// be treated as proof that a multi-step task is complete.
public struct AgentExecutionResult: Equatable, Sendable {
    public let summary: String
    public let evidence: ActionEvidence

    public init(summary: String, evidence: ActionEvidence = .unverified) {
        self.summary = String(summary.prefix(1000))
        self.evidence = evidence
    }
}

public enum AgentRunResult: Equatable, Sendable {
    case response(String)
    case clarification(String)
    case executed(AgentExecutionResult)
}

public enum AgentContractError: Error, Equatable, LocalizedError {
    case emptyPlan
    case tooManyActions
    case duplicateTool(String)
    case invalidTool(String)
    case unknownTool(String)
    case unsupportedCapability(String)
    case duplicateControl(Int)
    case invalidControl(Int)
    case invalidAction
    case invalidObjective
    case missingTarget
    case invalidText
    case invalidDestination
    case duplicateAction
    case approvalRequired
    case approvalDenied

    public var errorDescription: String? {
        switch self {
        case .emptyPlan: return "The agent plan is empty."
        case .tooManyActions: return "The agent plan exceeds the execution bound."
        case .duplicateTool(let id): return "The tool inventory contains duplicate ID \(id)."
        case .invalidTool(let id): return "The tool inventory contains an invalid ID."
        case .unknownTool(let id): return "The plan references unavailable tool \(id)."
        case .unsupportedCapability(let kind): return "The selected tool does not support \(kind)."
        case .duplicateControl(let id): return "The control snapshot contains duplicate ID \(id)."
        case .invalidControl(let id): return "The action does not match visible control \(id)."
        case .invalidAction: return "The action contains fields that do not belong to its kind."
        case .invalidObjective: return "The request objective exceeds the supported bound."
        case .missingTarget: return "This action requires a visible target."
        case .invalidText: return "This action requires bounded, nonempty text."
        case .invalidDestination: return "Browse destinations must be credential-free HTTPS URLs."
        case .duplicateAction: return "The plan contains a repeated action."
        case .approvalRequired: return "This plan needs explicit approval before execution."
        case .approvalDenied: return "Execution was not approved."
        }
    }
}

/// Structural validation only. It does not grant approval. The executor must
/// discover a fresh inventory and re-resolve controls immediately before acting.
public enum AgentPlanValidator {
    public static func validate(_ plan: AgentPlan, tools: [AgentTool],
                                controls: [AgentControl] = []) throws -> AgentPlan {
        guard !plan.truncated else { throw AgentContractError.tooManyActions }
        guard !plan.actions.isEmpty else { throw AgentContractError.emptyPlan }

        var toolIDs = Set<String>()
        for tool in tools {
            guard !tool.id.isEmpty, tool.id.utf8.count <= 128 else {
                throw AgentContractError.invalidTool(tool.id)
            }
            guard toolIDs.insert(tool.id).inserted else {
                throw AgentContractError.duplicateTool(tool.id)
            }
        }
        var controlIDs = Set<Int>()
        for control in controls {
            guard controlIDs.insert(control.id).inserted else {
                throw AgentContractError.duplicateControl(control.id)
            }
        }

        var seen = Set<AgentAction>()
        for action in plan.actions {
            guard action.text.utf8.count <= 4000 else { throw AgentContractError.invalidText }
            guard let toolID = action.toolID, !toolID.isEmpty, toolID.utf8.count <= 128 else {
                throw AgentContractError.unknownTool(action.toolID ?? "")
            }
            guard let tool = tools.first(where: { $0.id == toolID }) else {
                throw AgentContractError.unknownTool(toolID)
            }
            guard tool.capabilities.contains(action.kind) else {
                throw AgentContractError.unsupportedCapability(action.kind.rawValue)
            }
            try validate(action, controls: controls)
            guard seen.insert(action).inserted else { throw AgentContractError.duplicateAction }
        }
        return plan
    }

    private static func validate(_ action: AgentAction, controls: [AgentControl]) throws {
        switch action.kind {
        case .open, .focus, .quit, .inspect:
            guard action.targetID == nil, action.destination == nil, action.text.isEmpty else {
                throw AgentContractError.invalidAction
            }
        case .browse:
            guard action.targetID == nil, action.text.isEmpty, let destination = action.destination,
                  destination.utf8.count <= 2048, isCredentialFreeHTTPS(destination) else {
                throw AgentContractError.invalidDestination
            }
        case .press:
            guard action.destination == nil, action.text.isEmpty else {
                throw AgentContractError.invalidAction
            }
            guard let targetID = action.targetID else { throw AgentContractError.missingTarget }
            guard let control = controls.first(where: { $0.id == targetID }), control.kind == .press else {
                throw AgentContractError.invalidControl(targetID)
            }
        case .setText:
            guard action.destination == nil else { throw AgentContractError.invalidAction }
            guard let targetID = action.targetID else { throw AgentContractError.missingTarget }
            guard !action.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentContractError.invalidText
            }
            guard let control = controls.first(where: { $0.id == targetID }), control.kind == .setText else {
                throw AgentContractError.invalidControl(targetID)
            }
        }
    }

    private static func isCredentialFreeHTTPS(_ value: String) -> Bool {
        guard value.rangeOfCharacter(from: .controlCharacters) == nil,
              let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.port == nil else { return false }
        return true
    }
}

/// Platform-neutral routing contract. Implementations may use deterministic
/// grammar, a local model, or both; no hosted inference is implied.
public protocol AgentRouting {
    func route(_ request: AgentContext) async throws -> AgentRoute
}

/// Produces a bounded plan from the request and the current tool inventory.
public protocol AgentPlanning {
    func plan(_ request: AgentContext, tools: [AgentTool]) async throws -> AgentPlan
}

/// Implemented separately for macOS, Windows, Linux, Android and iOS. The
/// executor owns platform permissions and must revalidate before every action.
public protocol AgentExecutor {
    var platform: AgentPlatform { get }
    var capabilities: Set<AgentCapability> { get }
    func discoverTools() async throws -> [AgentTool]
    /// The original request is supplied by the runtime, not by the planner, so
    /// request-aware safety policy and UI inspection retain the user's objective.
    func execute(_ plan: AgentPlan, request: AgentContext, approval: AgentApproval) async throws -> AgentExecutionResult
}

/// Composes the contracts and fails closed before invoking an executor. The
/// default requires approval; `.notRequired` is reserved for an adapter policy
/// that has already applied the existing explicit-command safety rules.
public struct AgentRuntime {
    private let router: any AgentRouting
    private let planner: any AgentPlanning
    private let executor: any AgentExecutor

    public init(router: any AgentRouting, planner: any AgentPlanning, executor: any AgentExecutor) {
        self.router = router
        self.planner = planner
        self.executor = executor
    }

    public var platform: AgentPlatform { executor.platform }
    public var capabilities: Set<AgentCapability> { executor.capabilities }

    public func run(_ request: AgentContext, approval: AgentApproval = .required) async throws -> AgentRunResult {
        guard request.objective.utf8.count <= AgentContext.maximumObjectiveBytes else {
            throw AgentContractError.invalidObjective
        }
        let route = try await router.route(request)
        switch route {
        case .answer(let text):
            return .response(text)
        case .clarify(let text):
            return .clarification(text)
        case .plan:
            let tools = try await executor.discoverTools()
            let plan = try await planner.plan(request, tools: tools)
            let validated = try AgentPlanValidator.validate(plan, tools: tools, controls: request.controls)
            switch approval {
            case .granted, .notRequired:
                break
            case .required:
                throw AgentContractError.approvalRequired
            case .denied:
                throw AgentContractError.approvalDenied
            }
            let result = try await executor.execute(validated, request: request, approval: approval)
            return .executed(result)
        }
    }
}
