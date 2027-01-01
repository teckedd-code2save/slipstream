import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit
import CryptoKit
import SlipstreamCore

/// A single, geometrically identified window capture used for visual grounding.
/// The image is evidence for the model; the executor separately verifies the
/// window and image before and after a reviewed click.
struct VisualGameCapture {
    let pid: pid_t
    let title: String
    let windowID: CGWindowID
    /// Window frame in the global Quartz coordinate space.
    let frame: CGRect
    let image: Data
    let contentHash: String
    let capturedAt: Date

    func sameWindow(as other: VisualGameCapture) -> Bool {
        guard pid == other.pid, windowID == other.windowID,
              frame.width.isFinite, frame.height.isFinite,
              other.frame.width.isFinite, other.frame.height.isFinite else { return false }
        return abs(frame.minX - other.frame.minX) <= 1 &&
            abs(frame.minY - other.frame.minY) <= 1 &&
            abs(frame.width - other.frame.width) <= 1 &&
            abs(frame.height - other.frame.height) <= 1
    }
}

/// A reviewed region in the visual game grid. Rows are numbered from the top
/// and columns from the left; the model never supplies a raw screen coordinate.
struct VisualGameRegion: Equatable {
    let id: Int
    let row: Int
    let column: Int
    let rows: Int
    let columns: Int

    var label: String { "Game area row \(row), column \(column)" }
    var candidate: DecisionCandidate { .init(id: id, kind: .press, label: label) }
}

struct PendingVisualGameAction {
    let capture: VisualGameCapture
    let region: VisualGameRegion
    let proposal: Proposal
}

enum VisualGame {
    static let rows = 8
    static let columns = 8

    static func regions() -> [VisualGameRegion] {
        (1...rows).flatMap { row in
            (1...columns).map { column in
                VisualGameRegion(id: (row - 1) * columns + column,
                                 row: row, column: column, rows: rows, columns: columns)
            }
        }
    }

    /// Map a grid center to the current window's global Quartz coordinates.
    static func point(for region: VisualGameRegion, in capture: VisualGameCapture) -> CGPoint? {
        guard region.rows == rows, region.columns == columns,
              (1...rows).contains(region.row), (1...columns).contains(region.column),
              capture.frame.width > 0, capture.frame.height > 0,
              capture.frame.width.isFinite, capture.frame.height.isFinite else { return nil }
        let x = Double(capture.frame.minX) + Double(capture.frame.width) *
            (Double(region.column) - 0.5) / Double(columns)
        let y = Double(capture.frame.minY) + Double(capture.frame.height) *
            (Double(region.row) - 0.5) / Double(rows)
        let point = CGPoint(x: CGFloat(x), y: CGFloat(y))
        return Desktop.isDisplayPoint(point) ? point : nil
    }

    /// Capture one bounded window image. This is intentionally separate from
    /// the fast live perception stream; semantic vision runs only for a decision
    /// or a fresh post-action observation, never for every streamed frame.
    static func capture(pid: pid_t, title: String, windowID: CGWindowID? = nil, probePermission: Bool = false) async throws -> VisualGameCapture {
        try await Access.withScreenCaptureAttempt(probe: probePermission) { () async throws -> VisualGameCapture in
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let candidates = content.windows.filter {
                $0.owningApplication?.processID == pid && $0.windowLayer == 0
            }
            let matches: [SCWindow]
            if let windowID {
                matches = candidates.filter { $0.windowID == windowID }
            } else {
                matches = title.isEmpty ? candidates : candidates.filter { $0.title == title }
            }
            // A title can differ between AX and ScreenCaptureKit. A single app
            // window is still unambiguous; multiple windows without a title match
            // must never be guessed. An explicit window ID never falls back to a
            // different window with the same title.
            let window = matches.count == 1 ? matches.first :
                (windowID == nil && matches.isEmpty && candidates.count == 1 ? candidates.first : nil)
            guard let window else {
                throw RuntimeError.message("The game window is missing or ambiguous. Activate its window and try again.")
            }
            let frame = window.frame
            guard frame.width > 0, frame.height > 0,
                  frame.width.isFinite, frame.height.isFinite else {
                throw RuntimeError.message("The game window has no usable capture bounds.")
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let pixelScale = Double(filter.pointPixelScale)
            let nativeWidth = Double(frame.width) * pixelScale
            let nativeHeight = Double(frame.height) * pixelScale
            guard nativeWidth > 0, nativeHeight > 0,
                  nativeWidth.isFinite, nativeHeight.isFinite else {
                throw RuntimeError.message("The game window has no usable capture scale.")
            }
            let scale = min(1, min(1280 / nativeWidth, 720 / nativeHeight))
            let config = SCStreamConfiguration()
            config.width = max(1, Int((nativeWidth * scale).rounded()))
            config.height = max(1, Int((nativeHeight * scale).rounded()))
            config.showsCursor = false
            config.capturesAudio = false
            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            await Access.screenCaptureSucceeded()
            guard let image = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]),
                  !image.isEmpty else {
                throw RuntimeError.message("The game window could not be captured.")
            }
            let hash = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
            return VisualGameCapture(pid: pid, title: title, windowID: window.windowID, frame: frame,
                                     image: image, contentHash: hash, capturedAt: Date())
        }
    }
}
