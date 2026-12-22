import Foundation

// Swift adaptation of Freefall's instant command grammar.
// https://github.com/walidboulanouar/freefall/blob/296e5fd65050366608cd101fd8dc8e2739c09315/src/freefall/instant.py
// Copyright (c) 2026 Freefall contributors. See Resources/Freefall-LICENSE.txt.
public enum BrowserCommand: String, Equatable, Sendable {
    case nextTab = "next tab", previousTab = "previous tab", newTab = "new tab"
    case back = "go back", forward = "go forward", reload, find
    case zoomIn = "zoom in", zoomOut = "zoom out", pageUp = "page up", pageDown = "page down"
}

public enum InstantCommand {
    // Match a whole command. A partial match must never start a subtask.
    public static func plan(_ input: String, catalog: ToolCatalog) -> RequestPlan? {
        let line = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        // A request for instructions has no authority to change the desktop.
        // Keep this conservative even when the local model reads the verb as a task.
        let tokens = RequestWords.tokens(line)
        let questions = ["how do i", "how can i", "how should i", "how to", "how would i",
                         "can you explain", "what happens if", "what is", "what are"]
        if questions.contains(where: { tokens.starts(with: RequestWords.tokens($0)) }) {
            return .conversation
        }
        guard line.count <= 120, !line.contains("?"), !line.contains("\n") else { return nil }
        var words = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
            .split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first == "please" || words.first == "please," { words.removeFirst() }
        if words.last == "please" { words.removeLast() }
        if words.starts(with: ["switch", "to"]), words.last != "tab" {
            words.replaceSubrange(0..<2, with: ["focus"])
        }
        guard let verb = words.first else { return nil }
        let addressIndex = words.starts(with: ["go", "to"]) ? 2 : (["open", "visit"].contains(verb) ? 1 : 0)
        if addressIndex > 0, words.indices.contains(addressIndex) {
            var host = words[addressIndex]
            if host.hasPrefix("https://") { host.removeFirst(8) }
            if host.hasSuffix("/") { host.removeLast() }
            if WebOrigin.url(host) != nil, !(verb == "open" && words.count == 2 && catalog.named(words[1]) != nil) {
                let tail = words.dropFirst(addressIndex + 1)
                let browser: InstalledTool?
                if tail.isEmpty {
                    let handlers = catalog.tools.filter { $0.actions.contains(.visit) }
                    browser = handlers.first { $0.pid != nil && $0.metadata.split(separator: " ").first == "front" }
                        ?? handlers.first { $0.defaults.contains(.search) }
                } else if tail.first == "in" || tail.first == "using" {
                    browser = catalog.named(tail.dropFirst().joined(separator: " "))
                } else { return nil }
                guard let browser, browser.actions.contains(.visit) else { return .clarify }
                return .execute([WorkspaceStep(kind: .visit, tool: browser, query: "", destination: host)])
            }
            if host.contains("://") || host.contains("@") || words[addressIndex].contains("://") {
                return .clarify
            }
        }
        if ["open", "launch", "focus", "quit", "close", "hide"].contains(verb),
           ![["open", "new", "tab"], ["open", "a", "new", "tab"], ["open", "the", "find", "bar"]].contains(words) {
            let target = words.dropFirst().joined(separator: " ")
            guard !target.isEmpty, !target.contains(where: { ",;:!".contains($0) }),
                  Set(words.dropFirst()).isDisjoint(with: ["and", "then", "if", "after", "before", "unless"]),
                  let app = catalog.named(target) else { return nil }
            let kind: WorkspaceStep.Kind
            switch verb {
            case "close", "quit": kind = .quit
            case "focus": kind = .focus
            case "hide": kind = .hide
            default: kind = .open
            }
            guard app.actions.contains(kind) else { return nil }
            let step = WorkspaceStep(kind: kind, tool: app, query: "")
            guard !ActionGate.needsReview([step], request: input) else { return nil }
            return .execute([step])
        }

        let command: BrowserCommand
        let phrase = words.joined(separator: " ")
        switch phrase {
        case "switch to next tab", "switch to the next tab", "go to the next tab": command = .nextTab
        case "switch to previous tab", "switch to the previous tab", "go to the previous tab": command = .previousTab
        case "open a new tab", "open new tab": command = .newTab
        case "scroll up", "scroll up a page": command = .pageUp
        case "scroll down", "scroll down a page": command = .pageDown
        case "refresh", "reload this page", "refresh the page": command = .reload
        case "find on this page", "open the find bar": command = .find
        default:
            guard let match = BrowserCommand(rawValue: phrase) else { return nil }
            command = match
        }
        let browsers = catalog.tools.filter {
            $0.pid != nil && $0.actions.contains(.search) && $0.metadata.split(separator: " ").first == "front"
        }
        guard browsers.count == 1, let app = browsers.first else { return nil }
        return .browser(command, app)
    }
}
