import Foundation

/// Routing separates authority scopes. The goal is a retrieval hint, never an instruction.
public struct IntentDecision: Decodable, Sendable {
    public enum Route: String, Decodable, Sendable { case conversation, controls, workspace }
    public let route: Route
    public let goal: String
}

/// Immutable identity and capabilities observed on this Mac for one request.
public struct InstalledTool: Equatable, Sendable {
    public let id: String
    public let name: String
    public let bundleID: String
    public let location: URL
    public let pid: Int32?
    public let metadata: String
    public let actions: [WorkspaceStep.Kind]
    public let defaults: [WorkspaceStep.Kind]
    public init(id: String, name: String, bundleID: String, location: URL, pid: Int32?,
                metadata: String, actions: [WorkspaceStep.Kind], defaults: [WorkspaceStep.Kind]) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.location = location
        self.pid = pid
        self.metadata = metadata
        self.actions = actions
        self.defaults = defaults
    }

    public var descriptionForModel: [String: String] {
        ["id": id, "name": name, "info": String(metadata.prefix(90)),
         "can": actions.map(\.rawValue).joined(separator: " "),
         "default": defaults.map(\.rawValue).joined(separator: " ")]
    }
}

public struct ToolCatalog: Sendable {
    public let tools: [InstalledTool]
    public init(_ tools: [InstalledTool]) { self.tools = tools }

    /// Rank only against the current inventory. No vocabulary or app aliases.
    public func ranked(for request: String, goal: String) -> [InstalledTool] {
        func tokens(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        let terms = tokens(request + " " + goal)
        let scored: [(InstalledTool, Int)] = tools.map { tool in
            let names = tokens(tool.name)
            var score = names.intersection(terms).count * 10
            if !names.isEmpty && names.isSubset(of: terms) { score += 50 }
            if !tool.defaults.isEmpty { score += 8 }
            if tool.pid != nil { score += 3 }
            score += tokens(tool.metadata + " " + tool.bundleID).intersection(terms).count * 2
            return (tool, score)
        }
        return scored.sorted { $0.1 > $1.1 }.map { $0.0 }
    }

    public func bind(_ plan: [PlannedStep]) throws -> [WorkspaceStep] {
        var seen = Set<String>()
        var closed = Set<String>()
        return try plan.enumerated().map { index, action in
            let matches = tools.filter { $0.id == action.toolID }
            guard matches.count == 1, let tool = matches.first, tool.actions.contains(action.kind),
                  !closed.contains(tool.id), action.kind != .interact || index == plan.count - 1,
                  seen.insert(tool.id + ":" + action.kind.rawValue + ":" + action.query).inserted else {
                throw RuntimeError.message("The plan did not match the available apps and actions. Nothing ran.")
            }
            if action.kind == .quit { closed.insert(tool.id) }
            return WorkspaceStep(kind: action.kind, tool: tool, query: action.query)
        }
    }
}
