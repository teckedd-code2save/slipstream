import Foundation
import AVFoundation
import SlipstreamCore

/// Explicit, local-only, cancellable voice session. Native Speech supplies
/// partial hypotheses. Whisper decodes short overlapping-in-time capture chunks.
@MainActor final class ActiveSpeechSession {
    private let live = LiveSpeech()
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var decoder: Task<Void, Never>?
    private var accumulated = ""

    func stop() {
        live.stop()
        recorder?.stop(); recorder = nil
        if let recordingURL { try? FileManager.default.removeItem(at: recordingURL) }
        recordingURL = nil
        decoder?.cancel()
        accumulated = ""
    }

    func run(runtime: LocalRuntime, allowed: @escaping () -> Bool,
             paused: @escaping () -> Bool, status: @escaping (String) -> Void,
             partial: @escaping (String) -> Void, utterance: @escaping (String) -> Void) async throws {
        defer { stop() }
        var useWhisper = false
        while !Task.isCancelled && allowed() {
            if paused() {
                status("Paused while Slipstream responds")
                try await Task.sleep(nanoseconds: 200_000_000)
                continue
            }
            if !useWhisper {
                let started = (try? await live.start(onPartial: partial)) == true
                try Task.checkCancellation()
                guard allowed() else { return }
                if started {
                    status("Listening · Apple Speech")
                    let startedAt = Date()
                    var changedAt = startedAt
                    var previous = ""
                    while allowed() && !paused() && !live.final && !live.failed {
                        try Task.checkCancellation()
                        if live.latest != previous { previous = live.latest; changedAt = Date() }
                        if !previous.isEmpty && Date().timeIntervalSince(changedAt) >= 1.5 { break }
                        if Date().timeIntervalSince(startedAt) >= 45 { break }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    guard allowed(), !paused() else { live.stop(); continue }
                    live.endInput()
                    for _ in 0..<20 {
                        if live.final || live.failed || !allowed() || paused() { break }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    let text = live.latest.trimmingCharacters(in: .whitespacesAndNewlines)
                    let failed = live.failed
                    live.stop()
                    try Task.checkCancellation()
                    if allowed() && !paused() && !failed && !text.isEmpty { utterance(text) }
                    if failed { useWhisper = true }
                    continue
                }
                useWhisper = true
            }
            guard runtime.whisperReady else { throw RuntimeError.message("On-device speech is unavailable. Install Whisper in Setup.") }
            try await whisperLoop(runtime: runtime, allowed: allowed, paused: paused, status: status, partial: partial, utterance: utterance)
        }
    }

    private func whisperLoop(runtime: LocalRuntime, allowed: @escaping () -> Bool,
                             paused: @escaping () -> Bool, status: @escaping (String) -> Void,
                             partial: @escaping (String) -> Void, utterance: @escaping (String) -> Void) async throws {
        while allowed() && !Task.isCancelled {
            if paused() {
                decoder?.cancel()
                if let decoder { await decoder.value }
                accumulated = ""
                status("Paused while Slipstream responds")
                try await Task.sleep(nanoseconds: 200_000_000)
                continue
            }
            status("Listening · Whisper")
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("slipstream-live-\(UUID().uuidString).wav")
            let r = try AVAudioRecorder(url: file, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false
            ])
            recorder = r; recordingURL = file
            r.isMeteringEnabled = true
            guard r.record() else { throw RuntimeError.message("Microphone recording could not start.") }
            let start = Date()
            var lastVoice = start
            var heard = false
            var endpoint = false
            while allowed() && !paused() && r.isRecording {
                try Task.checkCancellation()
                r.updateMeters()
                if r.averagePower(forChannel: 0) > -42 { heard = true; lastVoice = Date() }
                let elapsed = Date().timeIntervalSince(start)
                endpoint = (heard || !accumulated.isEmpty) && Date().timeIntervalSince(lastVoice) >= 1.2
                if endpoint || (heard && elapsed >= 3.5 && decoder == nil) || elapsed >= 20 { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            r.stop(); recorder = nil
            if let decoder { await decoder.value }
            recordingURL = nil
            guard !Task.isCancelled, allowed(), !paused() else {
                try? FileManager.default.removeItem(at: file); accumulated = ""; continue
            }
            if !heard {
                try? FileManager.default.removeItem(at: file)
                if !accumulated.isEmpty { let text = accumulated; accumulated = ""; utterance(text) }
                continue
            }
            let ended = endpoint
            decoder = Task { [weak self] in
                defer { try? FileManager.default.removeItem(at: file); self?.decoder = nil }
                guard let self else { return }
                do {
                    let text = try await runtime.transcribe(file)
                    try Task.checkCancellation()
                    guard allowed(), !paused() else { return }
                    self.accumulated = [self.accumulated, text].filter { !$0.isEmpty }.joined(separator: " ")
                    self.accumulated = String(self.accumulated.suffix(4000))
                    partial(self.accumulated)
                    if ended { let final = self.accumulated; self.accumulated = ""; utterance(final) }
                } catch {
                    if !Task.isCancelled { self.accumulated = ""; status("Whisper could not transcribe that segment") }
                }
            }
        }
    }
}
