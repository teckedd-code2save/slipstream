import AppKit
import CoreGraphics

/// A non-interactive, application-drawn pointer shown above other apps while
/// Slippy is guiding an action. It never consumes a click or changes input
/// focus; the actual Accessibility action still uses the reviewed target.
@MainActor final class SlippyPointerOverlay {
    private final class PointerView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let outer = NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 24, height: 24))
            NSColor.black.withAlphaComponent(0.8).setFill()
            outer.fill()
            let inner = NSBezierPath(ovalIn: NSRect(x: 6, y: 6, width: 18, height: 18))
            NSColor.systemPurple.setFill()
            inner.fill()
            NSColor.white.setStroke()
            inner.lineWidth = 1.5
            inner.stroke()
            let cross = NSBezierPath()
            cross.move(to: NSPoint(x: 15, y: 1))
            cross.line(to: NSPoint(x: 15, y: 29))
            cross.move(to: NSPoint(x: 1, y: 15))
            cross.line(to: NSPoint(x: 29, y: 15))
            cross.lineWidth = 1
            cross.stroke()
        }
    }

    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(at quartzPoint: CGPoint) {
        guard let point = Self.appKitPoint(for: quartzPoint) else { return }
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 30, height: 30),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = PointerView(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
            self.panel = panel
        }
        let size = NSSize(width: 30, height: 30)
        panel?.setFrame(NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                               width: size.width, height: size.height), display: true)
        panel?.orderFrontRegardless()
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        panel?.orderOut(nil)
        panel = nil
    }

    /// Convert Quartz's global top-left coordinates to AppKit's bottom-left
    /// coordinates, including displays above or to the left of the main screen.
    private static func appKitPoint(for point: CGPoint) -> NSPoint? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let bounds = CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
            guard bounds.width > 0, bounds.height > 0, bounds.contains(point) else { continue }
            let x = screen.frame.minX + (point.x - bounds.minX) * screen.frame.width / bounds.width
            let y = screen.frame.minY + (bounds.maxY - point.y) * screen.frame.height / bounds.height
            return NSPoint(x: x, y: y)
        }
        return nil
    }
}
