import Foundation

/// A single short model decision can bind a native action. Only compound or
/// ambiguous tasks need the larger planner. The model never supplies paths.
public struct IntentDecision: Decodable, Sendable {
    public enum Route: String, Codable, CaseIterable, Sendable {
        case open, focus, hide, quit, compose, search, play, controls, workspace, conversation
    }
    public let route: Route
    public let goal: String
    public init(route: Route, goal: String) { self.route = route; self.goal = goal }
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

    /// Match names, executable bundle stems and bundle components on word
    /// boundaries. An ambiguous installation is left for explicit selection.
    public func named(_ name: String) -> InstalledTool? {
        func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let wanted = words(name)
        guard !wanted.isEmpty else { return nil }
        var best = 0
        var matches: [InstalledTool] = []
        for tool in tools {
            let names = [words(tool.name), words(tool.location.deletingPathExtension().lastPathComponent)]
            var score = 0
            if names.contains(wanted) { score = 4 }
            else if names.contains(where: { $0.joined() == wanted.joined() }) { score = 3 }
            else if words(String(tool.bundleID.split(separator: ".").last ?? "")) == wanted { score = 2 }
            else if wanted.joined().count >= 3 && names.contains(where: { $0.suffix(wanted.count).elementsEqual(wanted) }) { score = 1 }
            if score > best { best = score; matches = [] }
            if score > 0 && score == best { matches.append(tool) }
        }
        if matches.count == 1 { return matches.first }
        let live = matches.filter { $0.pid != nil }
        return live.count == 1 ? live.first : nil
    }

    public func direct(_ decision: IntentDecision, request: String) -> WorkspaceStep? {
        guard let kind = WorkspaceStep.Kind(rawValue: decision.route.rawValue) else { return nil }
        let value = decision.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected: InstalledTool?
        var query = ""
        switch kind {
        case .compose, .search, .play:
            if kind == .play && !VideoDestination.supports(request) { return nil }
            if kind != .compose { query = value }
            if kind == .play && !value.isEmpty && !request.localizedCaseInsensitiveContains(value) {
                return nil
            }
            let role: WorkspaceStep.Kind = kind == .play ? .search : kind
            let explicit = tools.filter { candidate in
                candidate.actions.contains(kind) && request.localizedCaseInsensitiveContains(candidate.name)
            }
            if explicit.count > 1 { return nil }
            selected = explicit.first ?? tools.first(where: { $0.defaults.contains(role) })
        case .open, .focus, .quit, .hide:
            guard !value.isEmpty, request.localizedCaseInsensitiveContains(value) else { return nil }
            selected = named(value)
        case .interact: return nil
        }
        guard let tool = selected, tool.actions.contains(kind) else { return nil }
        return WorkspaceStep(kind: kind, tool: tool, query: query)
    }

    public func bind(_ plan: [PlannedStep]) throws -> [WorkspaceStep] {
        var seen = Set<String>()
        var closed = Set<String>()
        return try plan.enumerated().map { index, action in
            let matches = tools.filter { $0.id == action.toolID }
            guard matches.count == 1, let tool = matches.first, tool.actions.contains(action.kind),
                  !closed.contains(tool.id), (action.kind != .interact && action.kind != .play) || index == plan.count - 1,
                  seen.insert(tool.id + ":" + action.kind.rawValue + ":" + action.query).inserted else {
                throw RuntimeError.message("The plan did not match the available apps and actions. Nothing ran.")
            }
            if action.kind == .quit { closed.insert(tool.id) }
            return WorkspaceStep(kind: action.kind, tool: tool, query: action.query)
        }
    }
}
