import AppKit
import SwiftUI
import SlipstreamCore

/// A temporary, non-activating panel. Only the selected permission is sampled,
/// and only while the user is in System Settings. No UI scripting is required.
@MainActor final class PermissionGuide {
    private let state: AssistantState
    private let returnTo: (PermissionVisit.Destination) -> Void
    private var task: Task<Void, Never>?
    private var panel: NSPanel?
    private let key = "pendingPrivacyVisit"

    init(state: AssistantState, returnTo: @escaping (PermissionVisit.Destination) -> Void) {
        self.state = state
        self.returnTo = returnTo
    }

    func begin(_ access: Access, from destination: PermissionVisit.Destination) {
        finish()
        let target = state.permissionTarget.flatMap { NSRunningApplication(processIdentifier: $0) }
        var visit = PermissionVisit(permission: access.rawValue, destination: destination,
                                    bundleID: access == .accessibility ? target?.bundleIdentifier : nil)
        task = Task { [weak self] in
            guard let self else { return }
            var confirmed = 0
            var waiting = 0
            while !Task.isCancelled {
                let front = NSWorkspace.shared.frontmostApplication
                let inSettings = front?.bundleIdentifier == "com.apple.systempreferences"
                let back = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
                let entered = visit.enteredSettings
                let allowed = (inSettings || back) && self.state.samplePermission(access)
                let phase = visit.observe(settingsActive: inSettings, returned: back, allowed: allowed)
                if !entered && visit.enteredSettings {
                    UserDefaults.standard.set(try? JSONEncoder().encode(visit), forKey: self.key)
                }
                switch phase {
                case .expired, .returned:
                    self.finish()
                    self.state.refreshAccess(after: access)
                    return
                case .opening: break
                case .waiting, .granted:
                    if !visit.enteredSettings {
                        self.finish()
                        self.state.refreshAccess(after: access)
                        return
                    }
                    if inSettings {
                        waiting = allowed ? 0 : waiting + 1
                        if self.panel == nil || waiting == 20 || confirmed == 0 && allowed || confirmed > 0 && !allowed {
                            self.show(access, target: target?.localizedName, allowed: allowed, destination: destination, recovery: waiting >= 20)
                        }
                        if self.panel?.isVisible == false { self.panel?.orderFrontRegardless() }
                        confirmed = allowed ? confirmed + 1 : 0
                        if confirmed >= 3 {
                            self.finish()
                            self.returnTo(destination)
                            self.state.refreshAccess(after: access)
                            if access == .microphone && destination != .setup { self.state.startLaunchListening() }
                            return
                        }
                    } else {
                        self.panel?.orderOut(nil)
                    }
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func finish() {
        task?.cancel()
        task = nil
        panel?.orderOut(nil)
        panel = nil
        UserDefaults.standard.removeObject(forKey: key)
    }

    // macOS may ask to quit and reopen an app after granting screen capture.
    func restore() -> Bool {
        guard let data = UserDefaults.standard.data(forKey: key) else { return false }
        UserDefaults.standard.removeObject(forKey: key)
        guard var visit = try? JSONDecoder().decode(PermissionVisit.self, from: data),
              let access = Access(rawValue: visit.permission),
              visit.observe(settingsActive: false, returned: true, allowed: false) == .returned else { return false }
        returnTo(visit.destination)
        if let bundleID = visit.bundleID { state.selectControlTarget(bundleID) }
        state.refreshAccess(after: access)
        return true
    }

    private func show(_ access: Access, target: String?, allowed: Bool, destination: PermissionVisit.Destination, recovery: Bool) {
        let hint: String
        switch access {
        case .microphone: hint = "Turn on Slipstream under Microphone."
        case .screen: hint = "Enable Slipstream under Screen & System Audio Recording. Reopen if prompted."
        case .accessibility where Access.scoped:
            hint = "Select Slipstream and check access for " + (target ?? "the app you want to control") + ". An existing all-apps grant also works."
        case .accessibility: hint = "Enable Slipstream under Accessibility. Use + to add it from Applications if missing."
        }
        let content = HStack(spacing: 12) {
            Image(systemName: allowed ? "checkmark.circle.fill" : access.icon)
                .font(.system(size: 18)).foregroundStyle(allowed ? Color.green : lavender)
            VStack(alignment: .leading, spacing: 4) {
                Text(access.title).font(.headline)
                Text(allowed ? "Allowed · Returning to Slipstream" : recovery && access != .microphone
                     ? "Already enabled? This copy may have a different signing identity or a stale entry. Reinstall or reopen it, then choose Recheck." : hint)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if recovery && !allowed && access != .microphone {
                    HStack {
                        Button("Recheck") { [weak self] in self?.state.recheckPermission(access) }.controlSize(.small)
                        Button("Reopen Slipstream") {
                            let configuration = NSWorkspace.OpenConfiguration()
                            configuration.createsNewApplicationInstance = true
                            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { app, error in
                                Task { @MainActor in
                                    guard error == nil, let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                                        NSSound.beep()
                                        return
                                    }
                                    NSApp.terminate(nil)
                                }
                            }
                        }
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                    }.controlSize(.small)
                }
            }
            Spacer(minLength: 0)
            Button("Back") { [weak self] in
                self?.finish()
                self?.returnTo(destination)
                self?.state.refreshAccess(after: access)
            }.controlSize(.small)
        }.padding(15).frame(width: 338).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        let host = FirstClickHostingView(rootView: content)
        let window = panel ?? NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hidesOnDeactivate = false
        window.level = .floating
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = host
        window.setContentSize(host.fittingSize)
        if panel == nil, let frame = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: frame.maxX - window.frame.width - 16, y: frame.minY + 16))
        }
        panel = window
        window.orderFrontRegardless()
    }
}
