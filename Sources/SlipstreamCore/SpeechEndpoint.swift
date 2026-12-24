import Foundation

/// Energy-based speech endpoint detection for short audio frames.
/// It deliberately uses only RMS and duration so it can be tested without a microphone.
public struct SpeechEndpoint: Sendable {
    public enum Event: Equatable, Sendable { case speechStarted, speechEnded }
    private enum State: Sendable { case silence, speech }

    private let initialNoiseFloor: Double
    private let minimumSpeechDuration: TimeInterval
    private let minimumSilenceDuration: TimeInterval
    private var state: State = .silence
    private var noiseFloor: Double
    private var speechDuration: TimeInterval = 0
    private var silenceDuration: TimeInterval = 0
    private var started = false

    public init(noiseFloor: Double = 0.00045,
                minimumSpeechDuration: TimeInterval = 0.15,
                minimumSilenceDuration: TimeInterval = 0.9) {
        self.initialNoiseFloor = max(0.0001, noiseFloor)
        self.noiseFloor = self.initialNoiseFloor
        self.minimumSpeechDuration = max(0.01, minimumSpeechDuration)
        self.minimumSilenceDuration = max(0.1, minimumSilenceDuration)
    }

    public mutating func reset() {
        state = .silence
        noiseFloor = initialNoiseFloor
        speechDuration = 0
        silenceDuration = 0
        started = false
    }

    /// Returns an event only on a state transition. Short noise bursts do not
    /// produce an endpoint, and a turn is not ended until sustained silence.
    public mutating func sample(rms: Double, duration: TimeInterval) -> Event? {
        guard rms.isFinite, rms >= 0, duration.isFinite, duration > 0 else { return nil }
        let threshold = max(0.001, noiseFloor * 2.8)
        let voiced = rms > threshold

        switch state {
        case .silence:
            if voiced {
                speechDuration += duration
                silenceDuration = 0
                if !started && speechDuration >= minimumSpeechDuration {
                    started = true
                    state = .speech
                    return .speechStarted
                }
            } else {
                speechDuration = 0
                silenceDuration += duration
                adaptNoiseFloor(rms)
            }
        case .speech:
            if voiced {
                speechDuration += duration
                silenceDuration = 0
            } else {
                silenceDuration += duration
                if silenceDuration >= minimumSilenceDuration {
                    let completed = speechDuration >= minimumSpeechDuration
                    state = .silence
                    speechDuration = 0
                    silenceDuration = 0
                    started = false
                    if completed { return .speechEnded }
                }
            }
        }
        return nil
    }

    private mutating func adaptNoiseFloor(_ rms: Double) {
        // Adapt while there is no sustained speech. Once a turn has started,
        // pauses must not raise the floor and hide the rest of the utterance.
        noiseFloor += (rms - noiseFloor) * 0.08
        noiseFloor = min(0.01, max(0.0001, noiseFloor))
    }
}
