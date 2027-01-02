import Foundation
import AVFoundation
import Darwin
import SlipstreamCore

/// Compute on the tap thread, publish only at UI cadence.
final class InputMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var level = 0.0
    private var lastSample = ProcessInfo.processInfo.systemUptime
    private var lastVoiceSample = ProcessInfo.processInfo.systemUptime
    private var endpoint = SpeechEndpoint()
    private var endpointEnded = false
    var stalled: Bool { lock.withLock { ProcessInfo.processInfo.systemUptime - lastSample > 2 } }
    /// True while the microphone has captured actual speech within the window.
    /// The tap can flow and the meter can move on room noise without any
    /// speech-level energy, so this is the signal that a user is talking.
    func speechRecently(_ seconds: Double) -> Bool {
        lock.withLock { ProcessInfo.processInfo.systemUptime - lastVoiceSample < seconds }
    }
    func measure(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0,
              buffer.format.sampleRate > 0 else { return }
        var power: Float = 0
        for i in 0..<Int(buffer.frameLength) { power += samples[i] * samples[i] }
        let rms = sqrt(Double(power) / Double(buffer.frameLength))
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        lock.withLock {
            lastSample = ProcessInfo.processInfo.systemUptime
            if rms > 0.010 { lastVoiceSample = lastSample }
            level = max(level, min(1, log10(1 + rms * 400) / 1.45))
            if let event = endpoint.sample(rms: rms, duration: duration), event == .speechEnded {
                endpointEnded = true
            }
        }
    }
    func read() -> Double {
        lock.withLock { let value = level; level *= 0.55; return value }
    }
    func resetSpeechEndpoint() {
        lock.withLock { endpoint.reset(); endpointEnded = false }
    }
    func consumeSpeechEnded() -> Bool {
        lock.withLock {
            let ended = endpointEnded
            endpointEnded = false
            return ended
        }
    }
}

/// Local-only, cancellable voice session. Native Speech supplies
/// partial hypotheses. Whisper revises overlapping windows on a resident worker.
@MainActor final class ActiveSpeechSession {
    private let live = LiveSpeech()
    private let meter = InputMeter()
    private let engine = AVAudioEngine()
    private var process: Process?
    private var tapped = false
    func stop() {
        live.stop()
        engine.stop()
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    func run(runtime: LocalRuntime, allowed: @escaping () -> Bool,
             paused: @escaping () -> Bool, level: @escaping (Double) -> Void, status: @escaping (String) -> Void,
             diagnostic: @escaping (String) -> Void,
             partial: @escaping (String) -> Void, intent: @escaping (UUID, String) -> Void,
             utterance: @escaping (UUID, String) -> Void) async throws {
        let metering = Task { @MainActor in
            while !Task.isCancelled && allowed() {
                level(paused() ? 0 : meter.read())
                try await Task.sleep(nanoseconds: 60_000_000)
            }
        }
        defer { metering.cancel(); level(0); stop() }
        var useWhisper = runtime.whisperReady && !UserDefaults.standard.bool(forKey:"preferAppleSpeech")
        var fallbackTurnID: UUID?
        while !Task.isCancelled && allowed() {
            if paused() {
                status("Paused while Slipstream responds")
                try await Task.sleep(nanoseconds: 200_000_000)
                continue
            }
            if !useWhisper {
                let turn = UUID()
                let started = (try? await live.start(meter: meter, onPartial: { text in
                    partial(text)
                    intent(turn, text)
                })) == true
                try Task.checkCancellation()
                guard allowed() else { return }
                if started {
                    status("Listening · Apple Speech")
                    let startedAt = Date()
                    var changedAt = startedAt
                    var previous = ""
                    while allowed() && !paused() && !live.final && !live.failed {
                        try Task.checkCancellation()
                        if meter.consumeSpeechEnded() { break }
                        if live.latest != previous { previous = live.latest; changedAt = Date() }
                        if !previous.isEmpty && Date().timeIntervalSince(changedAt) >= 1.5 { break }
                        if Date().timeIntervalSince(startedAt) >= 45 { break }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    guard allowed(), !paused() else { live.stop(); continue }
                    live.endInput()
                    for _ in 0..<40 {
                        if live.final || live.failed || !allowed() || paused() { break }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    let text = live.latest.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finished = live.final
                    let failed = live.failed
                    live.stop()
                    try Task.checkCancellation()
                    // Only a clean final recognition result is an utterance.
                    // A timeout or error must never be promoted to a final command;
                    // earlier partials have already been revision updates.
                    if allowed() && !paused() && finished && !failed && !text.isEmpty { utterance(turn, text) }
                    if failed || !finished {
                        if runtime.whisperReady {
                            // Re-record with Whisper so a failed or incomplete
                            // Apple pass can supply a corrected final result.
                            // Keep the turn identity so an already submitted
                            // identical partial is not executed again.
                            fallbackTurnID = turn
                            useWhisper = true
                            continue
                        }
                        if failed || !text.isEmpty {
                            throw RuntimeError.message("Speech recognition did not finish. Check microphone access and speak again, or choose Whisper Live in Voice settings.")
                        }
                    }
                    continue
                }
                useWhisper = true
            }
            guard runtime.whisperReady else { throw RuntimeError.message("On-device speech is unavailable. Install Whisper in Setup.") }
            let initialTurnID = fallbackTurnID
            fallbackTurnID = nil
            try await whisperLoop(runtime: runtime, allowed: allowed, paused: paused, status: status,
                                  diagnostic: diagnostic, partial: partial, intent: intent, utterance: utterance,
                                  initialTurnID: initialTurnID)
        }
    }

    private func whisperLoop(runtime: LocalRuntime, allowed: @escaping () -> Bool,
                             paused: @escaping () -> Bool, status: @escaping (String) -> Void,
                             diagnostic: @escaping (String) -> Void,
                             partial: @escaping (String) -> Void, intent: @escaping (UUID, String) -> Void,
                             utterance: @escaping (UUID, String) -> Void,
                             initialTurnID: UUID? = nil) async throws {
        let worker = Process(), input = Pipe(), output = Pipe()
        worker.executableURL = try runtime.executable("slipstream-whisper")
        worker.currentDirectoryURL = worker.executableURL?.deletingLastPathComponent()
        worker.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": NSTemporaryDirectory()
        ]
        worker.arguments = [runtime.whisper.path, Locale.current.language.languageCode?.identifier == "en" ? "en" : "auto"]
        worker.standardInput = input; worker.standardOutput = output; worker.standardError = FileHandle.nullDevice
        let node = engine.inputNode
        let source = node.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = AVAudioConverter(from: source, to: format) else {
            throw RuntimeError.message("No compatible microphone is available.")
        }
        // Let a failed worker write trigger recovery instead of terminating the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let sink = AudioSink(converter: converter, writer: input.fileHandleForWriting)
        try worker.run(); process = worker
        let meter = self.meter
        meter.resetSpeechEndpoint()
        node.installTap(onBus: 0, bufferSize: 2048, format: source) { buffer, _ in meter.measure(buffer); sink.accept(buffer) }
        tapped = true
        engine.prepare()
        try engine.start()
        let turn = WhisperTurn()
        var turnID = initialTurnID ?? UUID()
        // Last time the decoder emitted any line. Whisper streams revisions
        // whenever voiced audio is being processed, so speech plus a long
        // silence from the worker means the pipeline wedged even though the
        // meter and engine are still alive.
        var lastOutput = Date()
        // Time of the last decoder line that carried actual text. Heartbeats
        // prove the pipe is alive while the voice detector is quiet, so the
        // status line can name the idle stage instead of failing blindly.
        var lastTextAt = Date()
        // Read short decoder updates as soon as the pipe is readable.
        let lines = AsyncStream<String> { continuation in
            let handle = output.fileHandleForReading
            DispatchQueue.global(qos: .userInitiated).async {
                defer { continuation.finish() }
                var remaining = Data()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { return }
                    remaining.append(chunk)
                    while let end = remaining.firstIndex(of: 10) {
                        continuation.yield(String(decoding: remaining[..<end], as: UTF8.self))
                        remaining.removeSubrange(...end)
                    }
                }
            }
        }
        let reader = Task { @MainActor in
            defer { turn.ended = true }
            for await line in lines {
                guard !Task.isCancelled, allowed(), !paused() else { continue }
                let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
                guard parts.count == 3 else { continue }
                lastOutput = Date()
                guard UInt32(parts[0]) == turn.epoch else { continue }
                if parts[1] == "h" { continue } // Keepalive: alive, voice detector quiet.
                lastTextAt = Date()
                // whisper-stream.cpp sends the complete PCM buffer for every
                // frame. Its text is therefore a new hypothesis for this turn,
                // not another chunk to append to the previous hypothesis.
                // Keep the raw revision separate from the cleaned caption so
                // corruption is evaluated against the current decoder frame.
                let revision = SpeechRevision.latest(String(parts[2]))
                let clean = SpeechRevision.usable(revision)
                // Corruption belongs to the current hypothesis, not forever to
                // the turn. A later clean revision can recover without ever
                // submitting a looping or otherwise unusable final result.
                // A wake-only prefix is different: it is safe to show and can
                // open the panel, but the router will not treat it as a command.
                turn.corrupt = clean != revision && !VoiceActivation.isWakeWord(clean)
                partial(turn.corrupt ? "" : clean)
                if parts[1] == "F" {
                    // A final frame supersedes every partial intent for this
                    // turn. In particular, an empty/corrupt final must not leave
                    // an older partial planner free to execute later.
                    intent(turnID, "")
                    let finalCaption = !turn.corrupt ? SpeechRevision.finalCaption(revision) : nil
                    turn.reset()
                    if let finalCaption { utterance(turnID, finalCaption) }
                    turnID = UUID()
                } else {
                    // Partial and revised hypotheses are intent updates, not
                    // final submissions. The UI router decides whether there
                    // is enough context to act while the user keeps speaking.
                    intent(turnID, turn.corrupt ? "" : clean)
                }
            }
        }
        defer { reader.cancel(); sink.setEpoch(nil) }
        var muted = false
        while allowed() && !Task.isCancelled {
            guard !turn.ended, worker.isRunning, engine.isRunning, !sink.failed, !meter.stalled else {
                throw RuntimeError.message("Whisper stopped. Restart listening or choose Apple Speech in Voice.")
            }
            if !muted, meter.speechRecently(4),
               Date().timeIntervalSince(lastOutput) > 10 {
                // The meter proves the tap and engine are alive and speech is
                // present, yet no decoder line arrived: the worker or the
                // audio conversion wedged without any observable failure.
                // Surface it, then let the listening loop restart the worker.
                diagnostic("The transcription worker stopped returning text while the microphone was live. Restarting it.")
                throw RuntimeError.message("Whisper stopped producing text while audio was live.")
            }
            if paused() != muted {
                muted.toggle()
                turn.epoch &+= 1
                turn.reset()
                turnID = UUID()
                sink.setEpoch(muted ? nil : turn.epoch)
            }
            status(muted ? "Updating models"
                : meter.speechRecently(6) && Date().timeIntervalSince(lastTextAt) > 4
                ? "Hearing you · recognizer idle — check mic input level"
                : "Listening · Whisper Live")
            try await Task.sleep(nanoseconds: 80_000_000)
        }
    }
}

@MainActor private final class WhisperTurn {
    var epoch: UInt32 = 1
    var ended = false
    var corrupt = false
    func reset() { corrupt = false }
}

// The audio callback never waits for the worker to read from the pipe.
private final class AudioSink: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let writer: FileHandle
    private let queue = DispatchQueue(label:"slipstream.audio.writer")
    private let lock = NSLock()
    private var epoch: UInt32? = 1
    private var backlog = 0
    private var error = false
    private var dryConversions = 0
    var failed: Bool { lock.withLock { error } }
    init(converter: AVAudioConverter, writer: FileHandle) {
        self.converter = converter; self.writer = writer
    }
    func setEpoch(_ value: UInt32?) { lock.withLock { epoch = value } }
    func accept(_ buffer: AVAudioPCMBuffer) {
        guard let id = lock.withLock({ epoch }) else { return }
        let frames = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate)) + 64
        guard let pcm = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: frames) else { return }
        var supplied = false
        let result = converter.convert(to: pcm, error: nil) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return buffer
        }
        if result == .error { lock.withLock { self.error = true }; return }
        guard pcm.frameLength > 0, let data = pcm.floatChannelData else {
            // A live tap buffer that repeatedly converts to silence means the
            // converter died (for example after an audio device change). The
            // worker would starve while the meter kept moving, so treat a run
            // of empty conversions like a write failure and force recovery.
            if lock.withLock({ dryConversions += 1; return dryConversions > 50 }) { error = true }
            return
        }
        lock.withLock { dryConversions = 0 }
        var packet = [id, pcm.frameLength].withUnsafeBytes { Data($0) }
        packet.append(Data(bytes:data[0], count:Int(pcm.frameLength)*4))
        let block = packet
        guard lock.withLock({ () -> Bool in
            if backlog >= 100 { error = true; return false }
            backlog += 1; return true
        }) else { return }
        queue.async { [self] in
            defer { lock.withLock { backlog -= 1 } }
            guard lock.withLock({ epoch == id }) else { return }
            do { try writer.write(contentsOf: block) } catch { lock.withLock { self.error = true } }
        }
    }
}
