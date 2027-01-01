import AppKit
import CoreGraphics
import SlipstreamCore

private let pointerEventTag: Int64 = 0x534C5054 // SLPT

/// Identify events posted by this guide without suppressing physical input.
func isSyntheticPointerEvent(_ event: NSEvent) -> Bool {
    event.cgEvent?.getIntegerValueField(.eventSourceUserData) == pointerEventTag
}

/// Gives the user a visible indication of the exact Accessibility target that
/// is about to be used. Ordinary AX actions still press the original AX element;
/// the separate reviewed visual-game path uses `click` after a successful glide.
@MainActor final class PointerGuide {
    private var generation = UUID()
    private let overlay = SlippyPointerOverlay()
    var onLocation: ((CGPoint?) -> Void)?

    func cancel() {
        generation = UUID()
        hide()
    }

    func hide() {
        overlay.hide()
        onLocation?(nil)
    }

    /// Show Slippy's pointer without moving anything. Waiting and failure
    /// states use it so the visible pointer marks the stage that owns the
    /// cursor even while no action is in flight.
    func showCursor(at point: CGPoint? = nil) {
        let target = point ?? CGEvent(source: nil)?.location
        guard let target, Desktop.isDisplayPoint(target) else { return }
        overlay.show(at: target)
        onLocation?(target)
    }

    /// Glide to a point while the caller's task and target remain current.
    /// Cancellation or a changed target throws before the caller performs its
    /// action. The caller treats a `false` result as a failed visible-pointer step.
    @discardableResult
    func move(to point: CGPoint, pid: pid_t,
              isCurrent: @escaping () -> Bool) async throws -> Bool {
        guard point.x.isFinite, point.y.isFinite, Desktop.isDisplayPoint(point),
              Access.canControl(pid),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return false
        }
        let id = UUID()
        generation = id
        guard let from = CGEvent(source: nil)?.location else { return false }
        overlay.show(at: from)
        onLocation?(from)
        let distance = hypot(Double(point.x - from.x), Double(point.y - from.y))
        let steps = distance < 4 ? 1 : 6
        let source = CGEventSource(stateID: .privateState)

        for step in 1...steps {
            try Task.checkCancellation()
            guard generation == id, isCurrent() else {
                throw RuntimeError.message("The target changed while showing it. No action was taken.")
            }
            let fraction = CGFloat(step) / CGFloat(steps)
            let next = CGPoint(
                x: from.x + (point.x - from.x) * fraction,
                y: from.y + (point.y - from.y) * fraction
            )
            guard let event = CGEvent(
                mouseEventSource: source, mouseType: .mouseMoved,
                mouseCursorPosition: next, mouseButton: .left
            ) else {
                return false
            }
            // Tag our events so a future input monitor can distinguish them
            // from physical mouse takeover. The event itself remains visible.
            event.setIntegerValueField(.eventSourceUserData, value: pointerEventTag)
            event.post(tap: .cghidEventTap)
            overlay.show(at: next)
            onLocation?(next)
            if step < steps { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        try Task.checkCancellation()
        guard generation == id, isCurrent() else {
            throw RuntimeError.message("The target changed while showing it. No action was taken.")
        }
        overlay.show(at: point)
        onLocation?(point)
        return true
    }

    /// Complete a reviewed mouse click after `move` has succeeded. Both events
    /// are created before either is posted, and the button is always released
    /// if cancellation or a target change interrupts the click.
    func click(at point: CGPoint, pid: pid_t, isCurrent: @escaping () -> Bool) async throws -> Bool {
        guard point.x.isFinite, point.y.isFinite, Desktop.isDisplayPoint(point),
              Access.canControl(pid),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let id = UUID()
        generation = id
        let source = CGEventSource(stateID: .privateState)
        overlay.show(at: point)
        onLocation?(point)
        guard let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: .left) else { return false }
        for event in [down, up] {
            event.setIntegerValueField(.eventSourceUserData, value: pointerEventTag)
        }
        guard generation == id, isCurrent() else {
            throw RuntimeError.message("The target changed before the click. No action was taken.")
        }
        down.post(tap: .cghidEventTap)
        defer { up.post(tap: .cghidEventTap) }
        try await Task.sleep(nanoseconds: 40_000_000)
        try Task.checkCancellation()
        guard generation == id, isCurrent() else {
            throw RuntimeError.message("The target changed during the click. The mouse button was released.")
        }
        return true
    }
}
