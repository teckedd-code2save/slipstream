import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox
import SlipstreamCore

enum SlipstreamBuild {
    static var label: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let revision = info?["SlipstreamRevision"] as? String ?? "local"
        return version + " · " + revision
    }
}

final class BubblePanel: NSPanel {
    var onDismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event: NSEvent) {
        // A non-activating panel still needs to become key for its TextField
        // and buttons. Do this before AppKit routes the click to a control.
        if event.type == .leftMouseDown && !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }
    override func cancelOperation(_ sender: Any?) { onDismiss?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDismiss?() } else { super.keyDown(with: event) }
    }
}

/// A non-activating panel must still deliver the first click to its controls
/// while another application is frontmost. NSHostingView otherwise consumes
/// that click while trying to make the panel key.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Use the event position, not the later pointer position, when deciding whether
/// a click was outside the panel. Keep AppKit's bottom-left screen coordinates;
/// CGEvent locations use a different Y axis and must not be compared to a panel frame.
private func bubbleEventScreenLocation(_ event: NSEvent) -> CGPoint {
    if let window = event.window {
        let point = window.convertPoint(toScreen: event.locationInWindow)
        return CGPoint(x: point.x, y: point.y)
    }
    // Windowless mouse events already use AppKit screen coordinates.
    return event.locationInWindow
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let state = AssistantState()
    var statusItem: NSStatusItem?
    var panel: BubblePanel?
    private var dock: NSPanel?
    private lazy var guide = PermissionGuide(state: state) { [weak self] destination in
        guard let self else { return }
        if destination == .setup {
            self.state.setupPage = 3
            self.showSetup()
        } else {
            self.state.settingsTab = destination == .privacy ? "Privacy" : "General"
            self.showSettings()
        }
    }
    private var wakeRecovery = WakeRecovery()
    var setup: NSWindow?
    var settings: NSWindow?
    private var couldListenBeforeSettings = false
    var cancellables = Set<AnyCancellable>()
    var observer: NSObjectProtocol?
    var sleepObservers: [NSObjectProtocol] = []
    var listeningItem: NSMenuItem?
    var localMouseMonitor: Any?
    var globalMouseMonitor: Any?
    var hotkey: EventHotKeyRef?
    var handler: EventHandlerRef?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory); state.applyAppearance()
        state.onPrivacyVisit = { [weak self] access in
            guard let self else { return }
            self.guide.begin(access, from: self.setup?.isVisible == true ? .setup :
                (self.state.settingsTab == "Privacy" ? .privacy : .settings))
        }
        state.canHearDock = { [weak self] in
            guard let self else { return false }
            return self.state.activeListening && self.settings?.isVisible != true &&
                self.setup?.isVisible != true && !self.wakeRecovery.isSuspended
        }
        state.onShowBubble = { [weak self] in self?.showBubble(focusInput: false) }
        state.onWorkspaceComplete = { [weak self] in
            guard let self, self.state.response.isEmpty else { return }
            self.dismissBubble()
        }
        state.onShowSettings = { [weak self] in self?.showSettings() }
        state.onShowSetup = { [weak self] in self?.showSetup() }
        state.onReady = { [weak self] in
            guard let self else { return }
            self.setup?.orderOut(nil)
            self.state.startLaunchListening()
            if !self.state.activeListening || !self.state.prompt.isEmpty {
                self.showBubble(focusInput: !self.state.prompt.isEmpty)
            }
        }
        statusItem = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        statusItem?.button?.image = markImage()
        let menu = NSMenu()
        let build = NSMenuItem(title: "Slipstream " + SlipstreamBuild.label, action: nil, keyEquivalent: "")
        build.isEnabled = false
        menu.addItem(build)
        menu.addItem(.separator())
        for (title,action,key) in [("Open Slipstream",#selector(toggleBubble),""),
            ("Settings…",#selector(showSettings),","),("Set up local models…",#selector(showSetup),""),
            ("Start listening",#selector(toggleListening),""),
            ("Clear conversation",#selector(clearConversation),""),
            ("Stop current task",#selector(stopTask),""),
            ("Quit Slipstream",#selector(quit),"q")] {
            let item = NSMenuItem(title:title,action:action,keyEquivalent:key); item.target = self; menu.addItem(item)
            if action == #selector(toggleListening) { listeningItem = item }
        }
        statusItem?.menu = menu
        state.$activeListening.combineLatest(state.$streamingWindow, state.$showListeningDock).sink { [weak self] enabled, streaming, _ in
            Task { @MainActor in
                guard let self else { return }
                self.updateDock()
                self.listeningItem?.title = enabled ? "Stop listening" : "Start listening"
                self.statusItem?.button?.toolTip = streaming ? "Slipstream — microphone and window stream active" : enabled ? "Slipstream — microphone session active" : "Slipstream"
            }
        }.store(in:&cancellables)
        for (name, reason) in [(NSWorkspace.willSleepNotification, WakeRecovery.Reason.system),
                               (NSWorkspace.screensDidSleepNotification, .display),
                               (NSWorkspace.sessionDidResignActiveNotification, .session)] {
            let token = NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.guide.finish()
                    self.wakeRecovery.sleep(reason, listening: self.state.activeListening)
                    self.state.stopActiveListening()
                    self.state.clearConversation()
                    self.dismissBubble()
                }
            }
            sleepObservers.append(token)
        }
        for (wake, reason) in [(NSWorkspace.didWakeNotification, WakeRecovery.Reason.system),
                               (NSWorkspace.screensDidWakeNotification, .display),
                               (NSWorkspace.sessionDidBecomeActiveNotification, .session)] {
            sleepObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: wake, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if self.wakeRecovery.wake(reason) {
                        self.state.startLaunchListening()
                    }
                }
            })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier { state.lastPID = app.processIdentifier }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            Task { @MainActor in
                guard let self else { return }
                self.state.lastPID = app.processIdentifier
                // An app opened by a completed action activates itself right as the
                // result appears. Keep that feedback visible until the user dismisses it.
                let ownAction = self.state.consumeExpectedActivation(app)
                let freshResult = !self.state.response.isEmpty && Date().timeIntervalSince(self.state.lastResponseAt) < 1.5
                if self.panel?.isVisible == true && !self.state.runningWorkspace && self.state.phase == "idle"
                    && !freshResult && !ownAction {
                    self.dismissBubble()
                }
            }
        }
        state.$shortcut.removeDuplicates().sink { [weak self] value in
            Task { @MainActor in self?.registerShortcut(value) }
        }.store(in:&cancellables)
        // Mouse-only monitoring is scoped to a visible bubble. No global key logging.
        Task {
            await state.refresh()
            if guide.restore() {
                if settings?.isVisible == true { state.startLaunchListening() }
                return
            }
            if !state.ready { showSetup() }
            else if settings?.isVisible != true && setup?.isVisible != true {
                state.startLaunchListening()
            }
        }

    }
    func markImage() -> NSImage {
        let image = NSImage(size:NSSize(width:20,height:20),flipped:false) { rect in
            let p = NSBezierPath()
            func q(_ x:CGFloat,_ y:CGFloat) -> CGPoint { CGPoint(x:x*rect.width,y:(1-y)*rect.height) }
            p.move(to:q(0.13,0.60)); p.curve(to:q(0.92,0.12),controlPoint1:q(0.32,0.12),controlPoint2:q(0.61,0.03))
            p.curve(to:q(0.56,0.35),controlPoint1:q(0.76,0.13),controlPoint2:q(0.67,0.20))
            p.curve(to:q(0.13,0.60),controlPoint1:q(0.38,0.63),controlPoint2:q(0.29,0.66)); p.close()
            p.move(to:q(0.08,0.87)); p.curve(to:q(0.81,0.39),controlPoint1:q(0.38,0.87),controlPoint2:q(0.46,0.35))
            p.curve(to:q(0.49,0.86),controlPoint1:q(0.72,0.58),controlPoint2:q(0.66,0.76))
            p.curve(to:q(0.08,0.87),controlPoint1:q(0.33,0.96),controlPoint2:q(0.18,0.93)); p.close()
            NSColor.black.setFill(); p.fill(); return true
        }
        image.isTemplate = true; return image
    }
    func registerShortcut(_ value:String) {
        if let hotkey { UnregisterEventHotKey(hotkey); self.hotkey = nil }
        if handler == nil {
            var spec = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, user in
                guard let user else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<AppDelegate>.fromOpaque(user).takeUnretainedValue()
                Task { @MainActor in owner.toggleBubble() }
                return noErr
            },1,&spec,Unmanaged.passUnretained(self).toOpaque(),&handler)
        }
        let modifier = value == "Control + Space" ? UInt32(controlKey) : UInt32(optionKey)
        let result = RegisterEventHotKey(UInt32(kVK_Space),modifier,EventHotKeyID(signature:0x534C4950,id:1),GetApplicationEventTarget(),0,&hotkey)
        if result != noErr { state.notice = "Shortcut unavailable. Choose another in Settings." }
    }
    @objc func toggleBubble() {
        if panel?.isVisible == true { dismissBubble() } else {
            resumeFromWakeIfNeeded()
            showBubble(focusInput: true)
        }
    }
    private func resumeFromWakeIfNeeded() {
        if wakeRecovery.userResume() { state.startLaunchListening() }
    }
    func dismissBubble(preservePrompt: Bool = false) {
        stopOutsideMonitoring()
        guard panel?.isVisible == true else { return }
        state.bubbleVisible = false
        state.focusPromptOnPresentation = false
        state.activeTranscript = ""
        state.response = ""
        if !state.activeListening || state.phase != "idle" {
            // Dismissal is also a takeover: Escape or an outside click stops
            // active work even when the microphone session stays on. Setup and
            // Settings may explicitly preserve an editable draft instead.
            state.cancel(); state.response = ""
            if !preservePrompt {
                state.prompt = ""
                state.promptFromTranscription = false
            }
        }
        panel?.orderOut(nil)
        updateDock()
    }
    private func updateDock() {
        guard state.activeListening, state.showListeningDock, !state.bubbleVisible, !wakeRecovery.isSuspended else {
            dock?.orderOut(nil)
            return
        }
        if dock == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 130, height: 38),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hidesOnDeactivate = false
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = FirstClickHostingView(rootView: ListeningDock(state: state) { [weak self] in
                self?.resumeFromWakeIfNeeded()
                self?.showBubble(focusInput: true)
            })
            dock = p
        }
        layoutPanels()
        dock?.orderFrontRegardless()
    }
    @objc private func screenChanged(_ notification: Notification) { layoutPanels() }
    private func layoutPanels() {
        guard let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        for window in [dock, panel].compactMap({ $0 }) {
            window.setFrameTopLeftPoint(NSPoint(x: round(frame.midX - window.frame.width / 2), y: frame.maxY - 4))
        }
    }
    private func shouldDismissBubble(at location: CGPoint, panel: BubblePanel) -> Bool {
        let point = NSPoint(x: location.x, y: location.y)
        if panel.frame.contains(point) { return false }
        // On newer macOS versions a status-item click can also reach the global
        // monitor. Let toggleBubble handle that click instead of dismissing and
        // immediately reopening the panel.
        if let button = statusItem?.button, let window = button.window {
            let statusFrame = window.convertToScreen(button.frame)
            if statusFrame.contains(point) { return false }
        }
        return true
    }
    private func startOutsideMonitoring() {
        stopOutsideMonitoring()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let location = bubbleEventScreenLocation(event)
            // Let the original click reach its destination untouched.
            MainActor.assumeIsolated {
                if isSyntheticPointerEvent(event) { return }
                if let self, let panel = self.panel, panel.isVisible,
                   event.window !== panel,
                   self.shouldDismissBubble(at: location, panel: panel) {
                    self.dismissBubble()
                }
            }
            return event
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            guard !isSyntheticPointerEvent(event) else { return }
            let location = bubbleEventScreenLocation(event)
            Task { @MainActor in
                guard let self, let panel = self.panel, panel.isVisible,
                      self.shouldDismissBubble(at: location, panel: panel) else { return }
                self.dismissBubble()
            }
        }
    }
    private func stopOutsideMonitoring() {
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor); self.localMouseMonitor = nil }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor); self.globalMouseMonitor = nil }
    }
    func showBubble(focusInput: Bool = false) {
        if panel?.isVisible == true {
            if focusInput {
                state.focusPromptOnPresentation = true
                state.bubblePresentation += 1
                panel?.makeKeyAndOrderFront(nil)
            }
            return
        }
        state.bubbleVisible = true
        state.focusPromptOnPresentation = focusInput
        dock?.orderOut(nil)
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier { state.lastPID = app.processIdentifier }
        if panel == nil {
            let p = BubblePanel(contentRect:NSRect(x:0,y:0,width:344,height:52),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = true; p.level = .floating
            p.becomesKeyOnlyIfNeeded = true
            p.isMovable = false; p.hidesOnDeactivate = false; p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
            p.onDismiss = { [weak self] in self?.dismissBubble() }
            p.contentView = FirstClickHostingView(rootView:BubbleView(state:state,
                onDismiss:{ [weak self] in self?.dismissBubble() },
                onHeightChange:{ [weak self] height in self?.resizeBubble(height:height) }))
            panel = p
        }
        layoutPanels()
        if focusInput {
            panel?.makeKeyAndOrderFront(nil)
        } else {
            panel?.orderFrontRegardless()
        }
        state.bubblePresentation += 1
        startOutsideMonitoring()
    }
    func resizeBubble(height: CGFloat) {
        guard let panel, height.isFinite else { return }
        let newHeight = max(52, min(320, ceil(height)))
        guard abs(panel.frame.height - newHeight) > 1 else { return }
        var r = panel.frame; r.origin.y += r.height-newHeight; r.size.height = newHeight
        if let screen = panel.screen {
            r.origin.y = max(screen.visibleFrame.minY, min(r.origin.y, screen.visibleFrame.maxY-newHeight))
        }
        panel.setFrame(r,display:true,animate:false)
    }
    func makeWindow<Content:View>(title:String, size:NSSize, content:Content) -> NSWindow {
        let w = NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        w.title = title; w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false; w.backgroundColor = .clear; w.isOpaque = false; w.hasShadow = true
        w.isMovableByWindowBackground = true; w.contentView = NSHostingView(rootView:content); w.center()
        return w
    }
    @objc func showSetup() {
        dismissBubble(preservePrompt: true)
        state.stopActiveListening()
        settings?.orderOut(nil)
        if setup == nil { setup = makeWindow(title:"Set up Slipstream",size:NSSize(width:850,height:640),content:SetupView(state:state)) }
        setup?.delegate = self
        NSApp.activate(ignoringOtherApps:true); setup?.makeKeyAndOrderFront(nil); setup?.orderFrontRegardless()
    }
    @objc func showSettings() {
        if settings?.isVisible != true {
            couldListenBeforeSettings = state.listenOnLaunch && state.useMicrophone && Access.microphone.granted
        }
        dismissBubble(preservePrompt: true)
        state.settingsOpened()
        setup?.orderOut(nil)
        if settings == nil { settings = makeWindow(title:"Slipstream Settings",size:NSSize(width:850,height:650),content:SettingsView(state:state)) }
        settings?.delegate = self
        NSApp.activate(ignoringOtherApps:true); settings?.makeKeyAndOrderFront(nil); settings?.orderFrontRegardless()
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settings || window === setup else { return }
        guide.finish()
        guard window === settings else { return }
        state.refreshAccess()
        if !couldListenBeforeSettings && !wakeRecovery.isSuspended { state.startLaunchListening() }
    }
    @objc func toggleListening() {
        wakeRecovery.cancel()
        if state.activeListening { state.stopActiveListening() }
        else { state.toggleActiveListening() }
    }
    @objc func clearConversation() { state.clearConversation() }
    @objc func stopTask() { state.cancel(); state.response = "Stopped." }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) {
        stopOutsideMonitoring(); state.close(); if let hotkey { UnregisterEventHotKey(hotkey) }; if let handler { RemoveEventHandler(handler) }
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for token in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }
}
@main struct SlipstreamApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate(); app.delegate = delegate; app.run()
        withExtendedLifetime(delegate) {}
    }
}
