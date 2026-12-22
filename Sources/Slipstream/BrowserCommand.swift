import AppKit
import Carbon.HIToolbox
import SlipstreamCore

extension BrowserCommand {
    // Only fixed navigation shortcuts. No arbitrary command or text injection.
    private var shortcut: (Int, CGEventFlags) {
        switch self {
        case .nextTab: return (kVK_Tab, .maskControl)
        case .previousTab: return (kVK_Tab, [.maskControl, .maskShift])
        case .newTab: return (kVK_ANSI_T, .maskCommand)
        case .back: return (kVK_ANSI_LeftBracket, .maskCommand)
        case .forward: return (kVK_ANSI_RightBracket, .maskCommand)
        case .reload: return (kVK_ANSI_R, .maskCommand)
        case .find: return (kVK_ANSI_F, .maskCommand)
        case .zoomIn: return (kVK_ANSI_Equal, .maskCommand)
        case .zoomOut: return (kVK_ANSI_Minus, .maskCommand)
        case .pageUp: return (kVK_PageUp, [])
        case .pageDown: return (kVK_PageDown, [])
        }
    }

    @MainActor func perform(in tool: InstalledTool, expected: pid_t?) async throws -> String {
        try Task.checkCancellation()
        guard let pid = tool.pid, expected == pid, Access.canControl(pid),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid,
              app.bundleIdentifier == tool.bundleID, app.bundleURL?.resolvingSymlinksInPath() == tool.location,
              let page = URL(string: "https://example.org/"),
              NSWorkspace.shared.urlsForApplications(toOpen: page).contains(where: {
                  $0.resolvingSymlinksInPath() == tool.location
              }), let window = Desktop.focusedWindow(pid) else {
            throw RuntimeError.message("I need control of the original browser window for this shortcut.")
        }
        let before = try await Desktop.collect(pid: pid, withVision: false, includeScreen: true, allowScreen: false, allowAX: true)
        try Task.checkCancellation()
        let (code, flags) = shortcut
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, !app.isTerminated,
              Access.canControl(pid), let current = Desktop.focusedWindow(pid), CFEqual(current, window) else {
            throw RuntimeError.message("The browser changed. No shortcut was sent.")
        }
        down.flags = flags
        up.flags = flags
        down.postToPid(pid)
        up.postToPid(pid)
        try await Task.sleep(nanoseconds: 300_000_000)
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, Access.canControl(pid),
           let after = try? await Desktop.collect(pid: pid, withVision: false, includeScreen: true, allowScreen: false, allowAX: true),
           before.text != after.text {
            return "Sent “\(rawValue)” to \(tool.name). The window changed."
        }
        return "Sent “\(rawValue)” to \(tool.name). I couldn't verify a change."
    }
}
