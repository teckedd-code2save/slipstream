import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AssistantState()
    var statusItem: NSStatusItem?
    var panel: BubblePanel?
    var setup: NSWindow?
    var settings: NSWindow?
    var cancellables = Set<AnyCancellable>()
    var observer: NSObjectProtocol?
    var hotkey: EventHotKeyRef?
    var handler: EventHandlerRef?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory); state.applyAppearance()
        state.onShowSettings = { [weak self] in self?.showSettings() }
        state.onShowSetup = { [weak self] in self?.showSetup() }
        state.onReady = { [weak self] in self?.setup?.orderOut(nil); self?.showBubble() }
        statusItem = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        statusItem?.button?.image = markImage()
        let menu = NSMenu()
        for (title,action,key) in [("Open Slipstream",#selector(toggleBubble),""),
            ("Settings…",#selector(showSettings),","),("Set up local models…",#selector(showSetup),""),
            ("Stop current task",#selector(stopTask),""),
            ("Quit Slipstream",#selector(quit),"q")] {
            let item = NSMenuItem(title:title,action:action,keyEquivalent:key); item.target = self; menu.addItem(item)
        }
        statusItem?.menu = menu
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier { state.lastPID = app.processIdentifier }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            Task { @MainActor in self?.state.lastPID = app.processIdentifier }
        }
        state.$shortcut.removeDuplicates().sink { [weak self] value in
            Task { @MainActor in self?.registerShortcut(value) }
        }.store(in:&cancellables)
        state.$response.combineLatest(state.$pending).sink { [weak self] response,pending in
            Task { @MainActor in self?.resizeBubble(expanded:!response.isEmpty || pending != nil) }
        }.store(in:&cancellables)
        Task { await state.refresh(); if state.ready { showBubble() } else { showSetup() } }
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
        if panel?.isVisible == true { state.cancel(); panel?.orderOut(nil) } else { showBubble() }
    }
    func showBubble() {
        guard state.ready else { showSetup(); return }
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier { state.lastPID = app.processIdentifier }
        if panel == nil {
            let p = BubblePanel(contentRect:NSRect(x:0,y:0,width:470,height:106),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = true; p.level = .floating
            p.isMovableByWindowBackground = true; p.hidesOnDeactivate = false; p.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView:BubbleView(state:state)); p.center(); panel = p
        }
        resizeBubble(expanded:!state.response.isEmpty || state.pending != nil)
        panel?.makeKeyAndOrderFront(nil)
    }
    func resizeBubble(expanded:Bool) {
        guard let panel else { return }
        let height: CGFloat = expanded ? 300 : 106
        var r = panel.frame; r.origin.y += r.height-height; r.size.height = height
        panel.setFrame(r,display:true,animate:panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    func makeWindow<Content:View>(title:String, size:NSSize, content:Content) -> NSWindow {
        let w = NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        w.title = title; w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false; w.backgroundColor = .clear; w.isOpaque = false; w.hasShadow = true
        w.isMovableByWindowBackground = true; w.contentView = NSHostingView(rootView:content); w.center()
        return w
    }
    @objc func showSetup() {
        if setup == nil { setup = makeWindow(title:"Set up Slipstream",size:NSSize(width:850,height:640),content:SetupView(state:state)) }
        NSApp.activate(ignoringOtherApps:true); setup?.makeKeyAndOrderFront(nil)
    }
    @objc func showSettings() {
        if settings == nil { settings = makeWindow(title:"Slipstream Settings",size:NSSize(width:850,height:650),content:SettingsView(state:state)) }
        NSApp.activate(ignoringOtherApps:true); settings?.makeKeyAndOrderFront(nil)
    }
    @objc func stopTask() { state.cancel(); state.response = "Stopped." }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) {
        state.close(); if let hotkey { UnregisterEventHotKey(hotkey) }; if let handler { RemoveEventHandler(handler) }
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}
@main struct SlipstreamApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate(); app.delegate = delegate; app.run()
        withExtendedLifetime(delegate) {}
    }
}
