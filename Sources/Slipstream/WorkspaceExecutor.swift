import AppKit
import UniformTypeIdentifiers
import SlipstreamCore

@MainActor enum WorkspaceExecutor {
    private static let workspace = NSWorkspace.shared
    private static let web = URL(string: "https://example.org/")!
    private static let draft = URL(string: "mailto:")!

    private static var cachedRoots: (Date, Set<URL>)?
    private static var scan: Task<Set<URL>, Never>?

    // Reuse only paths. Capabilities, running PIDs, defaults and executables
    // are re-read on every turn, including immediately before execution.
    static func applicationLocations() async -> Set<URL> {
        if let (stamp, paths) = cachedRoots, Date().timeIntervalSince(stamp) < 60 { return paths }
        if let scan { return await scan.value }
        let job = Task.detached(priority: .utility) { () -> Set<URL> in
            var locations = Set<URL>()
            let fm = FileManager.default
            let roots = fm.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask, .systemDomainMask])
                + [URL(fileURLWithPath: "/System/Applications"), URL(fileURLWithPath: "/System/Library/CoreServices")]
            for root in Set(roots) {
                guard let files = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let url as URL in files where url.pathExtension.lowercased() == "app" {
                    locations.insert(url.resolvingSymlinksInPath())
                }
            }
            return locations
        }
        scan = job
        let paths = await job.value
        cachedRoots = (Date(), paths)
        scan = nil
        return paths
    }

    static func discover() async throws -> ToolCatalog {
        let running = workspace.runningApplications.filter { !$0.isTerminated && $0.activationPolicy == .regular }
        let processes = running.compactMap { app -> (URL, Int32)? in
            guard let url = app.bundleURL else { return nil }
            return (url.resolvingSymlinksInPath(), app.processIdentifier)
        }
        let browser = workspace.urlForApplication(toOpen: web)?.resolvingSymlinksInPath()
        let mail = workspace.urlForApplication(toOpen: draft)?.resolvingSymlinksInPath()
        let browsers = Set(workspace.urlsForApplications(toOpen: web).map { $0.resolvingSymlinksInPath() })
        let mailers = Set(workspace.urlsForApplications(toOpen: draft).map { $0.resolvingSymlinksInPath() })
        let front = workspace.frontmostApplication?.processIdentifier
        let ownID = Bundle.main.bundleIdentifier
        var candidates = await applicationLocations()
        if let browser { candidates.insert(browser) }
        if let mail { candidates.insert(mail) }
        let locations = candidates.union(browsers).union(mailers).union(processes.map { $0.0 })
        let result = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var tools: [InstalledTool] = []
            for url in locations.sorted(by: { $0.path < $1.path }) {
                guard url.isFileURL, url.pathExtension.lowercased() == "app",
                      let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier,
                      identifier != ownID, let info = bundle.infoDictionary,
                      info["CFBundlePackageType"] as? String == "APPL",
                      info["LSBackgroundOnly"] as? Bool != true, info["LSUIElement"] as? Bool != true,
                      let binary = bundle.executableURL, fm.isExecutableFile(atPath: binary.path) else { continue }
                let label = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? url.deletingPathExtension().lastPathComponent
                let name = String(label.prefix(90))
                guard !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
                let instances = processes.filter { $0.0 == url }
                let pid = instances.count == 1 ? instances.first?.1 : nil
                var actions: [WorkspaceStep.Kind] = [.open, .interact]
                var defaults: [WorkspaceStep.Kind] = []
                if pid != nil {
                    actions += [.focus, .hide]
                    if identifier != "com.apple.finder" { actions.append(.quit) }
                }
                if browsers.contains(url) || url == browser { actions += [.search, .play, .visit, .inspectSite] }
                if mailers.contains(url) || url == mail { actions.append(.compose) }
                if url == browser { defaults.append(.search) }
                if url == mail { defaults.append(.compose) }
                let category = (info["LSApplicationCategoryType"] as? String ?? "")
                    .replacingOccurrences(of: "public.app-category.", with: "")
                let docs = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
                let schemes = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
                let types = docs.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
                let formats = docs.flatMap { $0["CFBundleTypeExtensions"] as? [String] ?? [] }
                let links = schemes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
                // Use registered document types and App Store categories, never a list of app names.
                var media: [String] = []
                if actions.contains(.interact) && !actions.contains(.visit) {
                    let declared = types.compactMap { UTType($0) } + formats.prefix(40).compactMap { UTType(filenameExtension: $0) }
                    if category == "music" || declared.contains(where: { $0.conforms(to: .audio) }) { media.append("audio") }
                    if category == "video" || declared.contains(where: { $0.conforms(to: .movie) }) { media.append("video") }
                }
                let state = pid != nil && pid == front ? "front" : pid == nil ? "" : "running"
                var hints = [state, category]
                hints.append(contentsOf: links.prefix(5))
                hints.append(contentsOf: formats.prefix(10))
                hints.append(contentsOf: types.prefix(10))
                let metadata = hints.joined(separator: " ")
                tools.append(InstalledTool(id: "t\(tools.count)", name: name, bundleID: identifier,
                    location: url, pid: pid, metadata: metadata, actions: actions, defaults: defaults, media: media, category: category))
            }
            return ToolCatalog(tools)
        }.value
        try Task.checkCancellation()
        return result
    }

    private static func resolve(_ step: WorkspaceStep) throws -> URL {
        let tool = step.tool, url = tool.location
        guard url.resolvingSymlinksInPath() == url, let bundle = Bundle(url: url),
              bundle.bundleIdentifier == tool.bundleID, tool.bundleID != Bundle.main.bundleIdentifier,
              let exe = bundle.executableURL, FileManager.default.isExecutableFile(atPath: exe.path) else {
            throw RuntimeError.message("The selected app changed. Ask again.")
        }
        if step.kind == .inspectSite || step.kind == .search || step.kind == .play || step.kind == .visit || step.kind == .compose {
            let resource = step.kind == .compose ? draft : web
            guard workspace.urlForApplication(toOpen: resource)?.resolvingSymlinksInPath() == url || workspace.urlsForApplications(toOpen: resource).contains(where: { $0.resolvingSymlinksInPath() == url }) else {
                throw RuntimeError.message("The selected app no longer handles this request.")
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
            _ = try resolve(step)
            progress(step.summary)
            let name = url.deletingPathExtension().lastPathComponent
            do {
                switch step.kind {
                case .compose, .search, .play, .open, .interact, .visit, .inspectSite:
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    if let link = step.kind == .compose ? draft : step.searchURL {
                        let app = try await workspace.open([link], withApplicationAt: url, configuration: config)
                        guard !app.isTerminated else { throw RuntimeError.message("The selected app exited.") }
                        if step.kind == .visit || step.kind == .inspectSite {
                            results.append("Opened " + (link.host ?? link.absoluteString) + " in " + name + ".")
                            continue
                        }
                        if step.kind == .play {
                            results.append("Opened video results in " + name + ".")
                            continue
                        }
                        results.append(step.kind == .compose ? "Requested a blank draft in \(name). Nothing sent." : "Sent the search to \(name).")
                    } else {
                        let app = try await workspace.openApplication(at: url, configuration: config)
                        guard !app.isTerminated else { throw RuntimeError.message("\(name) exited.") }
                        results.append("Opened \(name).")
                    }
                case .focus, .hide, .quit:
                    let running = workspace.runningApplications.filter {
                        $0.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() && !$0.isTerminated && $0.activationPolicy == .regular
                    }
                    guard running.count == 1, let app = running.first, app.processIdentifier == step.tool.pid else { throw RuntimeError.message("Expected one running instance of \(name).") }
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
