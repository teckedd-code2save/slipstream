import AppKit
import SlipstreamCore

@MainActor enum WorkspaceExecutor {
    private static let aliases = [
        "chrome":"com.google.Chrome", "google chrome":"com.google.Chrome", "firefox":"org.mozilla.firefox",
        "safari":"com.apple.Safari", "brave":"com.brave.Browser", "brave browser":"com.brave.Browser",
        "edge":"com.microsoft.edgemac", "microsoft edge":"com.microsoft.edgemac", "arc":"company.thebrowser.Browser",
        "vs code":"com.microsoft.VSCode", "vscode":"com.microsoft.VSCode", "visual studio code":"com.microsoft.VSCode",
        "rider":"com.jetbrains.rider", "jetbrains rider":"com.jetbrains.rider", "intellij":"com.jetbrains.intellij",
        "intellij idea":"com.jetbrains.intellij", "xcode":"com.apple.dt.Xcode", "cursor":"com.todesktop.230313mzl4w4u92"
    ]
    private static let workspace = NSWorkspace.shared
    private static func resolve(_ step: WorkspaceStep) throws -> URL {
        if step.kind == .prepare, let goal = ToolIntent(rawValue:step.app) {
            if goal == .composeEmail, let url = goal.destination, let handler = workspace.urlForApplication(toOpen:url) { return handler }
            return try resolve(.init(.open, app:goal == .composeEmail ? "Mail" : goal.application))
        }
        let name = step.app.lowercased()
        let web = URL(string: "https://www.google.com/")!
        let url: URL?
        if ["browser","my browser","a browser","the browser","default browser"].contains(name) {
            url = workspace.urlForApplication(toOpen: web)
        } else if let id = aliases[name], let found = workspace.urlForApplication(withBundleIdentifier: id) {
            url = found
        } else if case .openApplication(let id)? = NativeCommand.parse("open " + name) {
            url = workspace.urlForApplication(withBundleIdentifier: id)
        } else {
            let fm = FileManager.default
            let roots = ["/Applications","/Applications/Utilities","/System/Applications","/System/Applications/Utilities",
                         fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
            let urls = roots.flatMap { path in
                (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            }
            var matches = Set(urls.filter {
                $0.pathExtension == "app" && $0.deletingPathExtension().lastPathComponent.lowercased() == name
            }.map { $0.resolvingSymlinksInPath() })
            for app in workspace.runningApplications where app.activationPolicy == .regular && app.localizedName?.lowercased() == name {
                if let path = app.bundleURL { matches.insert(path.resolvingSymlinksInPath()) }
            }
            guard matches.count < 2 else { throw RuntimeError.message("Multiple apps match \(step.app). Choose a more specific name.") }
            url = matches.first
        }
        guard let url, url.pathExtension == "app", let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier, id != Bundle.main.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL" else {
            throw RuntimeError.message("Could not find an installed application named \(step.app).")
        }
        if step.kind == .search {
            let handlers = workspace.urlsForApplications(toOpen: web)
            guard handlers.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) else {
                throw RuntimeError.message("\(step.app) is not registered to open web pages.")
            }
        }
        return url
    }

    struct Outcome {
        let summary: String
        let destination: URL
    }
    static func run(_ steps: [WorkspaceStep], inferred: Bool, approved: Bool,
                    progress: (String) -> Void) async throws -> Outcome {
        switch ActionGate.workspace(steps, inferred: inferred) {
        case .block(let reason): throw RuntimeError.message(reason)
        case .confirm where !approved: throw RuntimeError.message("This plan needs confirmation.")
        default: break
        }
        let urls = try steps.map { try resolve($0) }
        var results: [String] = []
        for (step, url) in zip(steps, urls) {
            try Task.checkCancellation()
            progress(step.summary)
            let name = url.deletingPathExtension().lastPathComponent
            do {
                switch step.kind {
                case .prepare, .search, .open:
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    if step.kind == .prepare, let goal = ToolIntent(rawValue:step.app), let link = goal.destination {
                        let app = try await workspace.open([link], withApplicationAt: url, configuration: config)
                        guard !app.isTerminated else { throw RuntimeError.message("The selected tool exited.") }
                        results.append([ToolIntent.composeEmail, .appleMailDraft, .outlookDraft, .gmailDraft].contains(goal) ? "Requested a new draft in \(name). Nothing sent." : "Opened \(goal.rawValue) settings.")
                    } else if let search = step.searchURL {
                        let app = try await workspace.open([search], withApplicationAt: url, configuration: config)
                        guard !app.isTerminated else { throw RuntimeError.message("The browser exited.") }
                        results.append("Sent the search to \(name).")
                    } else if url.lastPathComponent == "Finder.app" {
                        guard workspace.open(FileManager.default.homeDirectoryForCurrentUser) else { throw RuntimeError.message("Finder could not open your home folder.") }
                        results.append("Opened Finder.")
                    } else {
                        let app = try await workspace.openApplication(at: url, configuration: config)
                        guard !app.isTerminated else { throw RuntimeError.message("\(name) exited.") }
                        results.append("Opened \(name).")
                    }
                case .focus, .hide, .quit:
                    let running = workspace.runningApplications.filter {
                        $0.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() && !$0.isTerminated && $0.activationPolicy == .regular
                    }
                    guard running.count == 1, let app = running.first else { throw RuntimeError.message("Expected one running instance of \(name).") }
                    switch step.kind {
                    case .focus:
                        guard app.isActive || app.activate(options: []) else { throw RuntimeError.message("Could not activate \(name).") }
                    case .hide:
                        guard app.isHidden || app.hide() else { throw RuntimeError.message("Could not hide \(name).") }
                    case .quit:
                        guard app.bundleIdentifier != "com.apple.finder", app.terminate() else { throw RuntimeError.message("Could not request a normal quit for \(name).") }
                    default: break
                    }
                    func complete() -> Bool {
                        switch step.kind {
                        case .focus: return app.isActive
                        case .hide: return app.isHidden
                        default: return app.isTerminated
                        }
                    }
                    for _ in 0..<(step.kind == .quit ? 50 : 15) {
                        if complete() { break }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    guard complete() else { throw RuntimeError.message("Could not verify \(step.summary). Check for a save dialog.") }
                    results.append(step.kind == .quit ? "Quit \(name)." : (step.kind == .hide ? "Hid \(name)." : "Focused \(name)."))
                }
            } catch {
                throw RuntimeError.message((results + [error.localizedDescription]).joined(separator: " "))
            }
        }
        try Task.checkCancellation()
        guard let destination = urls.last else { throw RuntimeError.message("No application was selected.") }
        return Outcome(summary: results.joined(separator: " "), destination: destination.resolvingSymlinksInPath())
    }
}
