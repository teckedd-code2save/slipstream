import Foundation

/// One immutable, architecture-specific runtime archive embedded in a slim
/// app bundle. The archive is verified before it is extracted or executed.
public struct RuntimeManifest: Decodable, Equatable, Sendable {
    public let component: String
    public let archive: String
    public let url: String
    public let sha256: String
    public let size: Int64
    public let architecture: String

    public static func decode(from data: Data) throws -> Self {
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        try manifest.validate()
        return manifest
    }

    public static func decodeAll(from data: Data) throws -> [Self] {
        let manifests = try JSONDecoder().decode([Self].self, from: data)
        guard !manifests.isEmpty else { throw RuntimeError.message("The local runtime manifest is empty.") }
        var entries = Set<String>()
        for manifest in manifests {
            try manifest.validate()
            guard entries.insert("\(manifest.component)-\(manifest.architecture)").inserted else {
                throw RuntimeError.message("The local runtime manifest contains a duplicate component and architecture.")
            }
        }
        return manifests
    }

    public func validate() throws {
        guard ["ollama", "whisper"].contains(component),
              !archive.isEmpty, !archive.contains("/"), !archive.contains("\\"), !archive.contains(".."),
              archive.hasSuffix(".tar.gz"), archive.hasSuffix("-\(architecture).tar.gz"),
              let parsed = URL(string: url), parsed.scheme == "https", parsed.host == "github.com",
              parsed.user == nil, parsed.password == nil, parsed.port == nil,
              parsed.path.contains("/releases/download/"), parsed.lastPathComponent == archive,
              parsed.query == nil, parsed.fragment == nil,
              sha256.count == 64, sha256 == sha256.lowercased(), sha256.allSatisfy(\.isHexDigit),
              size > 0, ["arm64", "x86_64"].contains(architecture) else {
            throw RuntimeError.message("The local runtime manifest is invalid.")
        }
    }
}
