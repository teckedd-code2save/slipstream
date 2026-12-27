import XCTest
@testable import SlipstreamCore

final class RuntimeManifestTests: XCTestCase {
    private let archive = "Slipstream-runtime-ollama-test-arm64.tar.gz"
    private let url = "https://github.com/teckedd-code2save/slipstream/releases/download/preview-test/Slipstream-runtime-ollama-test-arm64.tar.gz"
    private let sha256 = String(repeating: "a", count: 64)

    private func data(component: String = "ollama", archive: String? = nil, url: String? = nil,
                      sha256: String? = nil, size: Int64 = 123, architecture: String = "arm64") -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "component": component,
            "archive": archive ?? self.archive,
            "url": url ?? self.url,
            "sha256": sha256 ?? self.sha256,
            "size": size,
            "architecture": architecture
        ])
    }

    func testDecodesPinnedRuntimeArchive() throws {
        let manifest = try RuntimeManifest.decode(from: data())
        XCTAssertEqual(manifest.component, "ollama")
        XCTAssertEqual(manifest.archive, archive)
        XCTAssertEqual(manifest.size, 123)
        XCTAssertEqual(manifest.architecture, "arm64")
    }

    func testDecodesACompleteManifestWithoutDuplicateEntries() throws {
        let whisperArchive = "Slipstream-runtime-whisper-test-arm64.tar.gz"
        let whisperURL = "https://github.com/teckedd-code2save/slipstream/releases/download/preview-test/\(whisperArchive)"
        let whisper = try JSONSerialization.data(withJSONObject: [
            "component": "whisper", "archive": whisperArchive, "url": whisperURL,
            "sha256": String(repeating: "b", count: 64), "size": 456, "architecture": "arm64"
        ])
        let ollamaObject = try JSONSerialization.jsonObject(with: data())
        let whisperObject = try JSONSerialization.jsonObject(with: whisper)
        let both = try JSONSerialization.data(withJSONObject: [ollamaObject, whisperObject])
        XCTAssertEqual(try RuntimeManifest.decodeAll(from: both).count, 2)
        let duplicate = try JSONSerialization.data(withJSONObject: [ollamaObject, ollamaObject])
        XCTAssertThrowsError(try RuntimeManifest.decodeAll(from: duplicate))
    }

    func testRejectsUnsafeOrUnverifiableManifests() {
        for invalid in [
            data(archive: "../runtime.tar.gz"),
            data(url: "http://github.com/example/runtime.tar.gz"),
            data(url: "https://example.com/example/runtime.tar.gz"),
            data(sha256: "not-a-checksum"),
            data(size: 0),
            data(architecture: "x86_64"),
            data(architecture: "unknown"),
            data(component: "other")
        ] {
            XCTAssertThrowsError(try RuntimeManifest.decode(from: invalid))
        }
    }
}
