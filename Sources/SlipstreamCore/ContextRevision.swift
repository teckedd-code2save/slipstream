import Foundation

/// Identifies the screen and accessibility snapshot used to make a decision.
/// The values are volatile execution metadata, not model instructions.
public struct ContextRevision: Equatable, Sendable {
    /// The live screen frame used for the decision, when one was available.
    public let screenFrameID: UInt64?
    /// A process-local signature of the accessible window and its controls.
    public let accessibilitySignature: Int
    /// Identifies the capture stream; frame numbers restart for each stream.
    public let screenStreamID: UUID?

    public init(screenFrameID: UInt64? = nil, accessibilitySignature: Int, screenStreamID: UUID? = nil) {
        self.screenFrameID = screenFrameID
        self.accessibilitySignature = accessibilitySignature
        self.screenStreamID = screenStreamID
    }

    /// Checks whether a fresh snapshot can still authorize the proposed action.
    /// The accessibility snapshot must always match. A changed live frame is
    /// accepted for a low-risk action only after the executor independently
    /// re-resolves its exact target; confirmed actions require identical frame
    /// and stream identifiers. An AX-only revision may be confirmed only by an
    /// AX-only snapshot, never by silently treating a later screen frame as the
    /// frame the model originally saw.
    public func matches(_ current: ContextRevision?, requireSameScreenFrame: Bool = false) -> Bool {
        guard let current, accessibilitySignature == current.accessibilitySignature else { return false }
        if requireSameScreenFrame {
            guard current.screenFrameID == screenFrameID, current.screenStreamID == screenStreamID else { return false }
        }
        return true
    }
}
