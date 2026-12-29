import Foundation
import SlipstreamCore

@MainActor extension LocalRuntime {
    static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unsupported"
        #endif
    }

    private var manifestURL: URL? {
        if let url = Bundle.main.url(forResource: "RuntimeManifest", withExtension: "json") { return url }
        return Bundle.main.resourceURL?.appendingPathComponent("RuntimeManifest.json")
    }

    private func manifests() throws -> [RuntimeManifest] {
        guard let manifestURL else { return [] }
        return try RuntimeManifest.decodeAll(from: Data(contentsOf: manifestURL))
    }

    private func component(for executableName: String) -> String? {
        switch executableName {
        case "ollama": return "ollama"
        case "slipstream-whisper": return "whisper"
        default: return nil
        }
    }

    private func bundledExecutable(component: String) -> URL? {
        let locations: [URL]
        if component == "whisper" {
            locations = [runtimeRoot.appendingPathComponent("whisper/slipstream-whisper")]
        } else {
            locations = [runtimeRoot.appendingPathComponent("ollama"), runtimeRoot.appendingPathComponent("bin/ollama")]
        }
        return locations.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func executable(in root: URL, component: String) -> URL? {
        let locations: [URL]
        if component == "whisper" {
            locations = [root.appendingPathComponent("whisper/slipstream-whisper")]
        } else {
            locations = [root.appendingPathComponent("ollama"), root.appendingPathComponent("bin/ollama")]
        }
        return locations.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The hash makes each published runtime immutable. A new app revision can
    /// therefore add a runtime without overwriting a working offline copy.
    private func installRoot(_ manifest: RuntimeManifest) -> URL {
        Self.base.appendingPathComponent("Runtimes", isDirectory: true)
            .appendingPathComponent("\(manifest.component)-\(manifest.architecture)-\(manifest.sha256)", isDirectory: true)
    }

    private func currentManifests() throws -> [RuntimeManifest] {
        let available = try manifests()
        guard !available.isEmpty else {
            throw RuntimeError.message("Runtime download metadata is missing. Use the packaged DMG or bundle the runtimes.")
        }
        let current = available.filter { $0.architecture == Self.architecture }
        guard current.count == 2, Set(current.map(\.component)) == Set(["ollama", "whisper"]) else {
            throw RuntimeError.message("The local runtime manifest does not match this Mac's architecture.")
        }
        return current
    }

    /// If an app update changes the pinned archive, an older verified runtime
    /// remains available offline until the new one has completed installation.
    private func fallbackExecutable(component: String) -> URL? {
        let root = Self.base.appendingPathComponent("Runtimes", isDirectory: true)
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
        ) else { return nil }
        let candidates = children.compactMap { url -> (URL, Date)? in
            guard url.lastPathComponent.hasPrefix("\(component)-\(Self.architecture)-"),
                  let executable = executable(in: url, component: component) else { return nil }
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (executable, date)
        }.sorted { $0.1 > $1.1 }
        return candidates.first?.0
    }

    func runtimeExecutable(named name: String) throws -> URL {
        guard let component = component(for: name) else {
            throw RuntimeError.message("Unknown local runtime: \(name).")
        }
        // Full packages from earlier releases keep using their bundled runtime.
        if let bundled = bundledExecutable(component: component) { return bundled }
        let available = (try? manifests()) ?? []
        for manifest in available where manifest.component == component && manifest.architecture == Self.architecture {
            if let installed = executable(in: installRoot(manifest), component: component) { return installed }
        }
        if let fallback = fallbackExecutable(component: component) { return fallback }
        let label = component == "ollama" ? "Ollama" : "Whisper"
        throw RuntimeError.message("The \(label) runtime is not installed. Open Setup and choose Install.")
    }

    /// Download and publish missing runtimes before setup asks Ollama for its
    /// existing model list. No model weights are downloaded by this method.
    func ensureRuntimesInstalled(progress: @escaping (String, Double?) -> Void) async throws {
        if bundledExecutable(component: "ollama") != nil, bundledExecutable(component: "whisper") != nil { return }
        let current = try currentManifests()
        for component in ["ollama", "whisper"] {
            if bundledExecutable(component: component) != nil { continue }
            guard let manifest = current.first(where: { $0.component == component }) else { continue }
            if executable(in: installRoot(manifest), component: component) != nil { continue }
            try await installRuntime(manifest, progress: progress)
        }
    }

    private func installRuntime(_ manifest: RuntimeManifest, progress: @escaping (String, Double?) -> Void) async throws {
        let label = manifest.component == "ollama" ? "Ollama runtime" : "Whisper runtime"
        let partial = Self.base.appendingPathComponent(".downloads/\(manifest.archive).part")
        try await downloadRuntime(manifest, to: partial, label: label, progress: progress)

        let staging = Self.base.appendingPathComponent("Runtimes/.staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        progress("Extracting \(label)", nil)
        try await extract(partial, to: staging)
        guard executable(in: staging, component: manifest.component) != nil else {
            throw RuntimeError.message("The verified \(label) archive has an unexpected layout.")
        }

        let destination = installRoot(manifest)
        if FileManager.default.fileExists(atPath: destination.path) {
            if executable(in: destination, component: manifest.component) != nil {
                try? FileManager.default.removeItem(at: partial)
                return
            }
            // Only an incomplete directory is replaced. A working installation
            // is never removed in place during an update.
            try FileManager.default.removeItem(at: destination)
        }
        // Renaming within Application Support publishes the complete directory
        // atomically; an interrupted download cannot expose a partial runtime.
        try FileManager.default.moveItem(at: staging, to: destination)
        try? FileManager.default.removeItem(at: partial)
        progress("\(label) ready", 1)
    }

    private func downloadRuntime(_ manifest: RuntimeManifest, to partial: URL,
                                 label: String, progress: @escaping (String, Double?) -> Void,
                                 allowFreshRetry: Bool = true) async throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: partial.path) {
            let size = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size == manifest.size {
                if (try? Self.hash(partial)) == manifest.sha256 { return }
                try manager.removeItem(at: partial)
            } else if size > manifest.size || size == 0 {
                try manager.removeItem(at: partial)
            }
        }
        try manager.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        var arguments = [
            "--fail", "--location", "--proto", "=https", "--proto-redir", "=https", "--retry", "3"
        ]
        if manager.fileExists(atPath: partial.path) { arguments += ["--continue-at", "-"] }
        arguments += ["--output", partial.path, manifest.url]
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            throw RuntimeError.message("Could not start the \(label) download.")
        }
        defer {
            if process.isRunning { process.terminate(); process.waitUntilExit() }
        }
        while process.isRunning {
            try Task.checkCancellation()
            let size = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > manifest.size {
                process.terminate(); process.waitUntilExit()
                try? manager.removeItem(at: partial)
                throw RuntimeError.message("\(label) download exceeded the pinned size. Retry for a fresh download.")
            }
            progress("Downloading \(label)", min(1, Double(size) / Double(manifest.size)))
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        process.waitUntilExit()
        try Task.checkCancellation()
        let size = (try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if process.terminationStatus != 0 {
            // A redirect can report an error after the complete file arrived.
            // Verify that case before discarding a usable download.
            if size == manifest.size {
                if (try? Self.hash(partial)) == manifest.sha256 { return }
                try? manager.removeItem(at: partial)
            } else if size > manifest.size {
                try? manager.removeItem(at: partial)
                throw RuntimeError.message("\(label) download exceeded the pinned size. Retry for a fresh download.")
            }
            // curl 33 means the server refused the Range request. Retry once
            // without -C - instead of repeatedly appending to a partial file.
            if process.terminationStatus == 33, allowFreshRetry {
                try? manager.removeItem(at: partial)
                return try await downloadRuntime(manifest, to: partial, label: label,
                                                 progress: progress, allowFreshRetry: false)
            }
            throw RuntimeError.message("\(label) download failed. Retry to resume.")
        }
        guard size == manifest.size else {
            if size > manifest.size {
                try? manager.removeItem(at: partial)
                throw RuntimeError.message("\(label) download exceeded the pinned size. Retry for a fresh download.")
            }
            // Keep a short partial file so the next attempt can resume it.
            throw RuntimeError.message("\(label) download was incomplete. Retry to resume.")
        }
        progress("Verifying \(label)", nil)
        guard (try? Self.hash(partial)) == manifest.sha256 else {
            try? manager.removeItem(at: partial)
            throw RuntimeError.message("\(label) checksum mismatch. Retry for a fresh download.")
        }
    }

    private func extract(_ archive: URL, to destination: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-xzf", archive.path, "-C", destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            throw RuntimeError.message("Could not start runtime extraction.")
        }
        defer {
            if process.isRunning { process.terminate(); process.waitUntilExit() }
        }
        while process.isRunning {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RuntimeError.message("The verified runtime archive could not be extracted. Retry the installation.")
        }
    }
}
