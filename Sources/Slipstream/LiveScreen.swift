import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit
import CoreMedia
import CoreImage
import Vision
import CryptoKit

struct ScreenObservation: Sendable {
    let pid: pid_t
    let title: String
    let text: String
    let image: Data?
    let capturedAt: Date
    /// Identifies the capture stream; frame numbers restart for each stream.
    let streamID: UUID
    /// Identifies the captured frame so a queued UI update cannot publish stale OCR.
    let frameID: UInt64
    /// Core Graphics identity of the exact window, when Accessibility supplied it.
    let windowID: CGWindowID?
    /// Identifies the processed image, or OCR when no image was requested.
    let contentHash: String
}

/// Processes a bounded live frame feed off the UI thread. Only the latest
/// pending frame is retained, so OCR cannot build an ever-growing backlog.
private final class ScreenOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    private let context = CIContext()
    private let processingQueue = DispatchQueue(label: "slipstream.perception.ocr", qos: .userInitiated)
    private let lock = NSLock()
    private var pendingFrame: (image: CIImage, id: UInt64)?
    private var nextFrameID: UInt64 = 0
    private var latestFrameID: UInt64 = 0
    private var processing = false
    private var cancelled = false
    private let pid: pid_t
    private let title: String
    private let windowID: CGWindowID?
    private let vision: Bool
    private let streamID: UUID
    private let deliver: (ScreenObservation) -> Void

    init(pid: pid_t, title: String, windowID: CGWindowID?, vision: Bool, streamID: UUID, deliver: @escaping (ScreenObservation) -> Void) {
        self.pid = pid; self.title = title; self.windowID = windowID; self.vision = vision; self.streamID = streamID; self.deliver = deliver
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }
    var isActive: Bool { lock.withLock { !cancelled } }

    /// Whether no newer raw frame is waiting. Planning uses the latest completed
    /// observation; execution can use this stricter check when it needs a
    /// settled frame for revision validation.
    func isCurrent(_ frameID: UInt64) -> Bool {
        lock.withLock { !cancelled && latestFrameID == frameID }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isCancelled, type == .screen, CMSampleBufferIsValid(sampleBuffer),
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let status = info.first?[.status] as? Int, status != SCFrameStatus.complete.rawValue { return }
        let source = CIImage(cvPixelBuffer: buffer)
        let shouldProcess = lock.withLock { () -> Bool in
            guard !cancelled else { return false }
            nextFrameID += 1
            let id = nextFrameID
            latestFrameID = id
            pendingFrame = (source, id)
            guard !processing else { return false }
            processing = true
            return true
        }
        if shouldProcess {
            // Keep sample callbacks responsive; OCR runs separately and only
            // the newest pending frame is retained while it works.
            processingQueue.async { [self] in processPendingFrames() }
        }
    }

    private func makeContentHash(_ png: Data?, ocr: String) -> String {
        let data = png ?? Data(ocr.utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func processPendingFrames() {
        while !isCancelled {
            guard let pending = lock.withLock({ () -> (image: CIImage, id: UInt64)? in
                guard !cancelled, let frame = pendingFrame else {
                    processing = false
                    return nil
                }
                pendingFrame = nil
                return frame
            }) else { return }
            let source = pending.image
            guard let frame = context.createCGImage(source, from: source.extent) else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            guard (try? VNImageRequestHandler(cgImage: frame).perform([request])) != nil else { continue }
            let ocr = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            // Publish each completed OCR result in processing order. A newer
            // raw frame may be pending, but it must not erase the last completed
            // context or starve the stream; LiveScreen rejects out-of-order UI
            // delivery and the next pending frame is processed immediately.
            guard !isCancelled else { return }
            let png = vision ? NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]) : nil
            let contentHash = makeContentHash(png, ocr: ocr)
            deliver(ScreenObservation(pid: pid, title: title, text: String(ocr.prefix(6000)), image: png, capturedAt: Date(), streamID: streamID, frameID: pending.id, windowID: windowID, contentHash: contentHash))
        }
        lock.withLock { processing = false }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            pendingFrame = nil
        }
    }
}

private final class ScreenStreamDelegate: NSObject, SCStreamDelegate, @unchecked Sendable {
    private let stopped: @Sendable (NSError) -> Void
    nonisolated init(stopped: @escaping @Sendable (NSError) -> Void) { self.stopped = stopped }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        stopped(error as NSError)
    }
}

@MainActor final class LiveScreen {
    private var stream: SCStream?
    private var streamDelegate: ScreenStreamDelegate?
    private var output: ScreenOutput?
    private var token = UUID()
    private var currentPID: pid_t?
    private var currentTitle: String?
    private var currentWindowID: CGWindowID?
    private var currentWindowIDRequested = false
    var isActive: Bool { stream != nil }
    func isCapturing(pid: pid_t, title: String, windowID: CGWindowID? = nil) -> Bool {
        guard stream != nil, currentPID == pid, currentTitle == title else { return false }
        if let windowID {
            return currentWindowIDRequested && currentWindowID == windowID
        }
        // A title-only caller may reuse only a stream that was itself started
        // with the unique-title fallback, never an exact-ID stream of unknown
        // provenance.
        return !currentWindowIDRequested
    }
    var isStreaming: Bool { stream != nil && latest != nil }
    var onObservation: ((ScreenObservation) -> Void)?
    private(set) var latest: ScreenObservation?
    var latestHash: String? { latest?.contentHash }

    func start(pid: pid_t, title: String, vision: Bool, windowID: CGWindowID? = nil, probePermission: Bool = false) async {
        guard Access.screenCaptureAttemptAllowed(probe: probePermission) else { stop(); return }
        if stream != nil, currentPID == pid, currentTitle == title,
           (windowID == nil ? !currentWindowIDRequested :
            currentWindowIDRequested && currentWindowID == windowID) { return }
        // A second caller may be waiting on SCShareableContent or startCapture.
        // Do not stop an existing stream or open another capture attempt in
        // that case; the owner of the in-flight attempt will report its result.
        guard Access.beginScreenCapture(probe: probePermission) else { return }
        defer { Access.endScreenCapture() }
        stop()
        let id = UUID(); token = id
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard token == id, !Task.isCancelled else { return }
            let windows = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
            let window: SCWindow
            if let windowID {
                // AX and Screen CaptureKit share the Core Graphics window ID.
                // Never fall back to a same-titled window when that identity
                // is no longer present.
                guard let match = windows.first(where: { $0.windowID == windowID }) else { return }
                window = match
            } else {
                let matches = title.isEmpty ? windows : windows.filter { $0.title == title }
                // Without an AX window ID, only a unique title is safe.
                guard matches.count == 1, let match = matches.first else { return }
                window = match
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let pixelScale = Double(filter.pointPixelScale)
            let nativeWidth = Double(window.frame.width) * pixelScale
            let nativeHeight = Double(window.frame.height) * pixelScale
            guard nativeWidth > 0, nativeHeight > 0, nativeWidth.isFinite, nativeHeight.isFinite else { return }
            let config = SCStreamConfiguration()
            let scale = min(1, min(1280 / nativeWidth, 720 / nativeHeight))
            config.width = max(1, Int((nativeWidth * scale).rounded()))
            config.height = max(1, Int((nativeHeight * scale).rounded()))
            config.showsCursor = false
            config.capturesAudio = false
            config.minimumFrameInterval = CMTime(value: 1, timescale: 2)
            config.queueDepth = 3
            let feed = ScreenOutput(pid: pid, title: title, windowID: window.windowID, vision: vision, streamID: id) { [weak self] observation in
                Task { @MainActor in
                    guard let self, self.token == id, self.output?.isActive == true else { return }
                    if let latest = self.latest, latest.streamID == id,
                       observation.frameID <= latest.frameID { return }
                    self.latest = observation
                    self.onObservation?(observation)
                }
            }
            let delegate = ScreenStreamDelegate { error in
                Task { @MainActor [weak self] in
                    guard let self, self.token == id else { return }
                    Access.captureFailed(error)
                    self.stop()
                }
            }
            let capture = SCStream(filter: filter, configuration: config, delegate: delegate)
            try capture.addStreamOutput(feed, type: .screen, sampleHandlerQueue: DispatchQueue(label: "slipstream.perception.screen", qos: .userInitiated))
            stream = capture; streamDelegate = delegate; output = feed
            currentPID = pid; currentTitle = title; currentWindowID = window.windowID
            currentWindowIDRequested = windowID != nil
            try await capture.startCapture()
            guard token == id, !Task.isCancelled else {
                if token == id { stop() } else { try? await capture.stopCapture() }
                return
            }
            Access.screenCaptureSucceeded()
        } catch {
            if token == id {
                if !(error is CancellationError) { Access.captureFailed(error) }
                stop()
            }
        }
    }

    /// The latest completed observation for this exact window. Completed OCR is
    /// published in order, so a pending raw frame does not erase valid context.
    /// No wall-clock freshness cutoff is applied to an active stream.
    func currentObservation(pid: pid_t, title: String) -> ScreenObservation? {
        guard let latest, output?.isActive == true, latest.streamID == token,
              latest.pid == pid, latest.title == title, latest.windowID == currentWindowID else { return nil }
        return latest
    }

    /// A stricter observation for execution revalidation: no newer raw frame
    /// may be waiting. This does not affect planning or static-screen context.
    func settledObservation(pid: pid_t, title: String) -> ScreenObservation? {
        guard let latest = currentObservation(pid: pid, title: title),
              output?.isCurrent(latest.frameID) == true else { return nil }
        return latest
    }

    func observation(pid: pid_t, title: String) -> ScreenObservation? {
        currentObservation(pid: pid, title: title)
    }

    /// The newest processed observation for the current app, independent of
    /// its title. A static window does not need a new frame to remain current:
    /// stream and frame identity, rather than wall-clock age, define currency.
    func currentObservation(pid: pid_t) -> ScreenObservation? {
        guard let latest, output?.isActive == true, latest.streamID == token,
              latest.pid == pid, latest.windowID == currentWindowID else { return nil }
        return latest
    }

    func stop() {
        token = UUID()
        output?.cancel()
        let previous = stream
        stream = nil; streamDelegate = nil; output = nil; latest = nil
        currentPID = nil; currentTitle = nil; currentWindowID = nil
        currentWindowIDRequested = false
        if let previous { Task { try? await previous.stopCapture() } }
    }
}
