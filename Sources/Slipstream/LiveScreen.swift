import AppKit
import ScreenCaptureKit
import CoreMedia
import CoreImage
import Vision

struct ScreenObservation: Sendable {
    let pid: pid_t
    let title: String
    let text: String
    let image: Data?
    let capturedAt: Date
}

/// Processes a bounded live frame feed off the UI thread. Only the latest result is kept.
private final class ScreenOutput: NSObject, SCStreamOutput {
    private let context = CIContext()
    private let pid: pid_t
    private let title: String
    private let vision: Bool
    private let deliver: (ScreenObservation) -> Void
    init(pid: pid_t, title: String, vision: Bool, deliver: @escaping (ScreenObservation) -> Void) {
        self.pid = pid; self.title = title; self.vision = vision; self.deliver = deliver
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer), let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let status = info.first?[.status] as? Int, status != SCFrameStatus.complete.rawValue { return }
        let source = CIImage(cvPixelBuffer: buffer)
        guard let frame = context.createCGImage(source, from: source.extent) else { return }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        guard (try? VNImageRequestHandler(cgImage: frame).perform([request])) != nil else { return }
        let ocr = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        let png = vision ? NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:]) : nil
        deliver(ScreenObservation(pid: pid, title: title, text: String(ocr.prefix(6000)), image: png, capturedAt: Date()))
    }
}

@MainActor final class LiveScreen {
    private var stream: SCStream?
    private var output: ScreenOutput?
    private var token = UUID()
    private var currentPID: pid_t?
    private var currentTitle: String?
    var isStreaming: Bool { stream != nil && latest != nil }
    private(set) var latest: ScreenObservation?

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
            let config = SCStreamConfiguration()
            let scale = min(1, 1280 / max(1, window.frame.width))
            config.width = max(1, Int(window.frame.width * scale))
            config.height = max(1, Int(window.frame.height * scale))
            config.showsCursor = false
            config.capturesAudio = false
            config.minimumFrameInterval = CMTime(value: 1, timescale: 2)
            config.queueDepth = 3
            let feed = ScreenOutput(pid: pid, title: title, vision: vision) { [weak self] observation in
                Task { @MainActor in
                    guard let self, self.token == id else { return }
                    self.latest = observation
                }
            }
            let capture = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: config, delegate: nil)
            try capture.addStreamOutput(feed, type: .screen, sampleHandlerQueue: DispatchQueue(label: "slipstream.perception.screen", qos: .userInitiated))
            stream = capture; output = feed; currentPID = pid; currentTitle = title
            try await capture.startCapture()
            guard token == id, !Task.isCancelled else { try? await capture.stopCapture(); return }
        } catch {
            if token == id {
                if (error as NSError).code == SCStreamError.Code.userDeclined.rawValue {
                    Access.screenKitAuthorized = false
                }
                stop()
            }
        }
    }

    func observation(pid: pid_t, title: String) -> ScreenObservation? {
        guard let latest, latest.pid == pid, latest.title == title, Date().timeIntervalSince(latest.capturedAt) <= 2 else { return nil }
        return latest
    }

    func stop() {
        token = UUID()
        let previous = stream
        stream = nil; output = nil; latest = nil; currentPID = nil; currentTitle = nil
        if let previous { Task { try? await previous.stopCapture() } }
    }
}
