import AppKit
import ApplicationServices
import ScreenCaptureKit
import Vision
import AVFoundation
import SlipstreamCore

enum Access: String, CaseIterable, Identifiable {
    case microphone, screen, accessibility
    var id: String { rawValue }
    var title: String { switch self { case .microphone: return "Microphone"; case .screen: return "Screen recording"; case .accessibility: return "Accessibility" } }
    var icon: String { switch self { case .microphone: return "mic"; case .screen: return "display"; case .accessibility: return "accessibility" } }
    var detail: String { switch self { case .microphone: return "For voice instructions"; case .screen: return "To understand your front window"; case .accessibility: return "To interact with applications" } }
    // A general AX trust check can succeed for a single target on macOS 27.3.
    // The system still authorizes each actual request to that app.
    static var usesAppSelection: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }
    static var controlInstructions: String {
        if usesAppSelection {
            return "Privacy & Security → System & App Protection Override → + → Slipstream → Choose Apps. Select only the apps you need and use Ask First. If Slipstream is missing, select it from Applications."
        }
        if #available(macOS 27.0, *) {
            return "Enable Slipstream in Privacy & Security → Device Control and Data Access."
        }
        return "Enable Slipstream in Privacy & Security → Accessibility."
    }
    var granted: Bool {
        switch self {
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .screen: return CGPreflightScreenCaptureAccess()
        case .accessibility: return AXIsProcessTrusted()
        }
    }
    @MainActor func request() async {
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
            else { openSettings() }
        case .screen: if !CGRequestScreenCaptureAccess() { openSettings() }
        case .accessibility:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            if !granted { openSettings() }
        }
    }
    func openSettings() {
        let pane: String
        switch self { case .microphone: pane = "Privacy_Microphone"; case .screen: pane = "Privacy_ScreenCapture"; case .accessibility:
            // The old link may only reach the privacy overview on 27.3.
            pane = Self.usesAppSelection ? "" : "Privacy_Accessibility" }
        let destination = "x-apple.systempreferences:com.apple.preference.security" + (pane.isEmpty ? "" : "?\(pane)")
        if let url = URL(string: destination), NSWorkspace.shared.open(url) { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") { NSWorkspace.shared.open(url) }
    }
}

struct DesktopTarget {
    let id: Int
    let element: AXUIElement
    let kind: ActionKind
    let label: String
    let pid: pid_t
    let window: AXUIElement
}
struct DesktopContext {
    let text: String
    let targets: [DesktopTarget]
    let image: Data?
    var candidates: [DecisionCandidate] { targets.map { .init(id: $0.id, kind: $0.kind, label: $0.label) } }
}
@MainActor enum Desktop {
    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &raw) == .success ? raw : nil
    }
    static func string(_ e: AXUIElement, _ key: String) -> String { attribute(e, key) as? String ?? "" }
    static func focusedWindow(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        guard let raw = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }
    static func collect(pid: pid_t, withVision: Bool, includeScreen: Bool, allowScreen: Bool, allowAX: Bool, liveObservation: ScreenObservation? = nil) async throws -> DesktopContext {
        guard includeScreen else { return DesktopContext(text: "Screen context not enabled by user.", targets: [], image: nil) }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, pid != ProcessInfo.processInfo.processIdentifier else {
            throw RuntimeError.message("No other application is focused. Switch to the application you want to use.")
        }
        var rows: [String] = ["Application: \(app.localizedName ?? "Unknown")"]
        var targets: [DesktopTarget] = []
        let window = allowAX && Access.accessibility.granted ? focusedWindow(pid) : nil
        if let window {
            rows.append("Window: \(string(window, kAXTitleAttribute).prefix(160))")
            var visited = 0
            func visit(_ node: AXUIElement, depth: Int) {
                guard depth <= 12, visited < 400, targets.count < 60 else { return }
                visited += 1
                let role = string(node, kAXRoleAttribute)
                let subrole = string(node, kAXSubroleAttribute)
                let label = [string(node, kAXTitleAttribute), string(node, kAXDescriptionAttribute), string(node, kAXHelpAttribute)].first(where: { !$0.isEmpty }) ?? ""
                if subrole == "AXSecureTextField" || role == "AXSecureTextField" { return }
                if role == "AXStaticText" {
                    let value = label.isEmpty ? string(node, kAXValueAttribute) : label
                    if !value.isEmpty { rows.append("Text: \(value.prefix(180))") }
                }
                var actions: CFArray?
                AXUIElementCopyActionNames(node, &actions)
                let enabled = (attribute(node, kAXEnabledAttribute) as? Bool) ?? true
                var settable: DarwinBoolean = false
                AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &settable)
                let kind: ActionKind? = enabled && ["AXTextField", "AXTextArea"].contains(role) && settable.boolValue ? .setText :
                    enabled && ["AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuButton"].contains(role) && (actions as? [String] ?? []).contains(kAXPressAction) ? .press : nil
                if let kind, !label.isEmpty {
                    let id = targets.count + 1
                    targets.append(DesktopTarget(id: id, element: node, kind: kind, label: String(label.prefix(160)), pid: pid, window: window))
                    let selected = (attribute(node, kAXSelectedAttribute) as? Bool).map { " selected=\($0)" } ?? ""
                    let checked = role == "AXCheckBox" ? " value=\(attribute(node, kAXValueAttribute) as? NSNumber ?? 0)" : ""
                    rows.append("Target \(id) [\(kind.rawValue)]: \(label.prefix(160))\(selected)\(checked)")
                }
                for child in (attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []) { visit(child, depth: depth + 1) }
            }
            visit(window, depth: 0)
        }
        var png: Data?
        if allowScreen && Access.screen.granted {
            let activeTitle = window.map { string($0, kAXTitleAttribute) } ?? ""
            if let liveObservation, liveObservation.pid == pid, liveObservation.title == activeTitle,
               Date().timeIntervalSince(liveObservation.capturedAt) <= 2 {
                rows.append("OCR: \(liveObservation.text)")
                return DesktopContext(text: String(rows.joined(separator: "\n").prefix(12_000)), targets: targets, image: withVision ? liveObservation.image : nil)
            }
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let candidates = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
            let title = window.map { string($0, kAXTitleAttribute) } ?? ""
            let matches = title.isEmpty ? candidates : candidates.filter { $0.title == title }
            if matches.count == 1, let candidate = matches.first {
                let config = SCStreamConfiguration()
                let scale = min(1, 1280 / max(1, candidate.frame.width))
                config.width = max(1, Int(candidate.frame.width * scale))
                config.height = max(1, Int(candidate.frame.height * scale)); config.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: candidate), configuration: config)
                let ocr = VNRecognizeTextRequest(); ocr.recognitionLevel = .fast
                try VNImageRequestHandler(cgImage: image).perform([ocr])
                let recognized = (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                rows.append("OCR: \(recognized.prefix(6000))")
                if withVision { png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) }
            }
        }
        return DesktopContext(text: String(rows.joined(separator: "\n").prefix(12_000)), targets: targets, image: png)
    }
    static func isStillValid(_ target: DesktopTarget) -> Bool {
        let role = string(target.element, kAXRoleAttribute)
        guard !role.isEmpty, role != "AXSecureTextField", string(target.element, kAXSubroleAttribute) != "AXSecureTextField",
              (attribute(target.element, kAXEnabledAttribute) as? Bool) != false else { return false }
        let label = [string(target.element, kAXTitleAttribute), string(target.element, kAXDescriptionAttribute), string(target.element, kAXHelpAttribute)].first(where: { !$0.isEmpty }) ?? ""
        return String(label.prefix(160)) == target.label
    }
    static func execute(_ target: DesktopTarget, proposal: Proposal) throws -> ActionEvidence {
        guard Access.accessibility.granted,
              let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated,
              let currentWindow = focusedWindow(target.pid), CFEqual(currentWindow, target.window),
              string(target.element, kAXSubroleAttribute) != "AXSecureTextField",
              string(target.element, kAXRoleAttribute) != "AXSecureTextField",
              (attribute(target.element, kAXEnabledAttribute) as? Bool) != false else {
            throw RuntimeError.message("The target changed or permission was revoked. Ask again.")
        }
        let role = string(target.element, kAXRoleAttribute)
        guard proposal.action == target.kind,
              (proposal.action == .press && ["AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuButton"].contains(role)) ||
              (proposal.action == .setText && ["AXTextField", "AXTextArea"].contains(role)) else {
            throw RuntimeError.message("The action is no longer available.")
        }
        let currentLabel = [string(target.element, kAXTitleAttribute), string(target.element, kAXDescriptionAttribute), string(target.element, kAXHelpAttribute)].first(where: { !$0.isEmpty }) ?? ""
        guard String(currentLabel.prefix(160)) == target.label else { throw RuntimeError.message("Target label changed. Ask again.") }
        let result: AXError
        switch proposal.action {
        case .press: result = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
        case .setText: result = AXUIElementSetAttributeValue(target.element, kAXValueAttribute as CFString, proposal.text as CFString)
        case .answer: throw RuntimeError.message("No action to execute.")
        }
        guard result == .success else { throw RuntimeError.message("macOS rejected the action (\(result.rawValue)).") }
        if proposal.action == .setText {
            guard string(target.element, kAXValueAttribute) == proposal.text else { throw RuntimeError.message("Text change could not be verified.") }
            return .verifiedText
        }
        return .unverified
    }
}
