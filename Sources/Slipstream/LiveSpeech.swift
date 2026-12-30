import AVFoundation
import Speech
import SlipstreamCore

/// Apple Speech supplies incremental hypotheses, but ONLY with on-device recognition.
@MainActor final class LiveSpeech {
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tapped = false
    private var token = UUID()
    private(set) var latest = ""
    private(set) var final = false
    private(set) var failed = false

    func start(meter: InputMeter, onPartial: @escaping (String) -> Void) async throws -> Bool {
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { return false }
        let authorization: SFSpeechRecognizerAuthorizationStatus
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            authorization = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        } else { authorization = SFSpeechRecognizer.authorizationStatus() }
        guard authorization == .authorized, !Task.isCancelled else { return false }
        stop()
        meter.resetSpeechEndpoint()
        let current = UUID(); token = current
        latest = ""; final = false; failed = false
        let buffer = SFSpeechAudioBufferRecognitionRequest()
        buffer.requiresOnDeviceRecognition = true
        buffer.shouldReportPartialResults = true
        buffer.contextualStrings = ["Hey Slipstream", "Slipstream", "Hey Slippy", "Slippy"]
        request = buffer
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { stop(); return false }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { audio, _ in
            meter.measure(audio)
            buffer.append(audio)
        }
        tapped = true
        task = recognizer.recognitionTask(with: buffer) { [weak self] result, error in
            let partial = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal == true
            let hasError = error != nil
            Task { @MainActor in
                guard let self, self.token == current else { return }
                if let partial {
                    self.latest = partial
                    // Partials are revision updates for the streaming planner.
                    // The final callback is handled separately by the session.
                    if !isFinal { onPartial(partial) }
                }
                if isFinal { self.final = true }
                // A final result accompanied by an error is not a valid
                // utterance. Partial hypotheses remain intent revisions only.
                if hasError { self.failed = true }
            }
        }
        do { engine.prepare(); try engine.start(); return true }
        catch { stop(); throw error }
    }

    func endInput() {
        engine.stop()
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        request?.endAudio()
    }
    func stop() {
        token = UUID()
        endInput()
        task?.cancel(); task = nil; request = nil
    }
}
