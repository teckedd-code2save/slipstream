import AppKit
import ScreenCaptureKit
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
    /// Identifies the processed image, or OCR when no image was requested.
    let contentHash: String
}

/// Processes a bounded live frame feed off the UI thread. Only the latest
/// pending frame is retained, so OCR cannot build an ever-growing backlog.
private final class ScreenOutput: NSObject, SCStreamOutput {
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
    private let vision: Bool
    private let streamID: UUID
    private let deliver: (ScreenObservation) -> Void

    init(pid: pid_t, title: String, vision: Bool, streamID: UUID, deliver: @escaping (ScreenObservation) -> Void) {
        self.pid = pid; self.title = title; self.vision = vision; self.streamID = streamID; self.deliver = deliver
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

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
        return Insecure.SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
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
            // If a newer frame arrived during OCR, discard this result rather
            // than publishing stale realtime context. The UI delivery path
            // checks the same sequence again before updating latest.
            let shouldDeliver = lock.withLock { !cancelled && latestFrameID == pending.id }
            guard shouldDeliver else { continue }
            let png = vision ? NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]) : nil
            let contentHash = makeContentHash(png, ocr: ocr)
            deliver(ScreenObservation(pid: pid, title: title, text: String(ocr.prefix(6000)), image: png, capturedAt: Date(), streamID: streamID, frameID: pending.id, contentHash: contentHash))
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

@MainActor final class LiveScreen {
    private var stream: SCStream?
    private var output: ScreenOutput?
    private var token = UUID()
    private var currentPID: pid_t?
    private var currentTitle: String?
    var isActive: Bool { stream != nil }
    func isCapturing(pid: pid_t, title: String) -> Bool {
        stream != nil && currentPID == pid && currentTitle == title
    }
    var isStreaming: Bool { stream != nil && latest != nil }
    var onObservation: ((ScreenObservation) -> Void)?
    private(set) var latest: ScreenObservation?
    var latestHash: String? { latest?.contentHash }

    func start(pid: pid_t, title: String, vision: Bool) async {
        guard Access.screen.granted else { stop(); return }
        if stream != nil, currentPID == pid, currentTitle == title { return }
        stop()
        let id = UUID(); token = id
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard token == id, !Task.isCancelled else { return }
            let windows = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
            let matches = title.isEmpty ? windows : windows.filter { $0.title == title }
            // Ambiguous window identity: never silently stream a different window.
            guard matches.count == 1, let window = matches.first else { return }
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
            let feed = ScreenOutput(pid: pid, title: title, vision: vision, streamID: id) { [weak self] observation in
                Task { @MainActor in
                    guard let self, self.token == id,
                          self.output?.isCurrent(observation.frameID) == true else { return }
                    self.latest = observation
                    self.onObservation?(observation)
                }
            }
            let capture = SCStream(filter: filter, configuration: config, delegate: nil)
            try capture.addStreamOutput(feed, type: .screen, sampleHandlerQueue: DispatchQueue(label: "slipstream.perception.screen", qos: .userInitiated))
            stream = capture; output = feed; currentPID = pid; currentTitle = title
            try await capture.startCapture()
            guard token == id, !Task.isCancelled else { try? await capture.stopCapture(); return }
        } catch {
            if token == id {
                Access.captureFailed(error)
                stop()
            }
        }
    }

    /// Returns the current stream observation without applying the freshness
    /// window. Execution uses this to detect a changed frame, not to reuse an
    /// old OCR result as new context.
    func currentObservation(pid: pid_t, title: String) -> ScreenObservation? {
        guard let latest, output?.isCurrent(latest.frameID) == true,
              latest.pid == pid, latest.title == title else { return nil }
        return latest
    }

    func observation(pid: pid_t, title: String) -> ScreenObservation? {
        guard let latest = currentObservation(pid: pid, title: title),
              Date().timeIntervalSince(latest.capturedAt) <= 2 else { return nil }
        return latest
    }

    func stop() {
        token = UUID()
        output?.cancel()
        let previous = stream
        stream = nil; output = nil; latest = nil; currentPID = nil; currentTitle = nil
        if let previous { Task { try? await previous.stopCapture() } }
    }
}
