import AppKit
import ApplicationServices
import CoreGraphics
@preconcurrency import ScreenCaptureKit
import Vision
import AVFoundation
import SlipstreamCore
import Darwin

struct ScreenCaptureBusy: Error {}

enum Access: String, CaseIterable, Identifiable {
    case microphone, screen, accessibility
    var id: String { rawValue }
    // Resolve the public target key at runtime so older SDKs and Macs still work.
    static let targetKey: String? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "kAXTrustedCheckOptionTargetBundleIdentifier")
            else { return nil }
        return symbol.assumingMemoryBound(to: CFString.self).pointee as String
    }()
    static var scoped: Bool { targetKey != nil || ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)) }

    private static func allApplicationsTarget() -> AnyObject? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "kAXTrustedCheckTargetAllApplications") else { return nil }
        return symbol.assumingMemoryBound(to: Unmanaged<AnyObject>?.self).pointee?.takeUnretainedValue()
    }

    // Some versions of macOS separate all-apps control from legacy AX trust.
    // On scoped systems AXIsProcessTrusted() can be true for just one allowed
    // app, so query the explicit all-apps target before using the legacy fallback.
    @MainActor static var systemControl: Bool {
        if !scoped { return AXIsProcessTrusted() }
        guard let targetKey, let all = allApplicationsTarget() else { return false }
        let options: [String: Any] = [targetKey: all, kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    @MainActor static func canControl(_ pid: pid_t?, prompt: Bool = false) -> Bool {
        guard let pid, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let id = app.bundleIdentifier else { return false }
        if systemControl { return true }
        // Readability is not proof of control on scoped macOS versions. Require
        // the target-specific grant rather than accepting an AX read fallback.
        guard let targetKey else {
            // A scoped OS without the per-target key has no scoped query at
            // all. Legacy trust is then the only evidence; a hard false here
            // would make control impossible no matter what the user grants.
            return AXIsProcessTrusted()
        }
        var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt]
        options[targetKey] = id
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    @MainActor static var screenConsent = ScreenConsent()
    @MainActor private static var requestedScreen = false
    @MainActor private static var screenCaptureStarting = false
    @MainActor private static var screenCaptureVerified = false
    @MainActor private static var screenCaptureValidationRequired = false
    @MainActor private static var screenCaptureProbePending = false
    @MainActor private static var screenCaptureRetryAfter: Date?
    @MainActor private static var lastScreenPreflight: Bool?
    @MainActor private static var screenRevocationPending = false
    @MainActor private static var lastCaptureFailure: String?
    @MainActor static var captureFailure: String? { lastCaptureFailure }

    /// Read preflight without prompting. A false reading only revokes the
    /// process-local validation after it has remained off; a transient false
    /// reading must not restart the same capture/prompt loop.
    @MainActor private static func screenPreflight() -> Bool {
        let current = CGPreflightScreenCaptureAccess()
        let now = Date()
        let previous = lastScreenPreflight
        let wasDenied = !screenConsent.captureAllowed
        let wasDisabled = screenConsent.hasBeenDisabled(now: now)
        _ = screenConsent.observe(enabled: current, now: now)
        if (wasDenied && screenConsent.captureAllowed) || (current && wasDisabled && previous == false) {
            // A sustained off/on transition is a new OS grant, not an
            // explicit retry. It may validate capture again automatically.
            screenCaptureValidationRequired = false
        }
        if current {
            screenRevocationPending = false
        } else if previous == true {
            screenRevocationPending = true
        }
        if !current && screenRevocationPending && screenConsent.hasBeenDisabled(now: now) {
            screenCaptureVerified = false
            screenRevocationPending = false
            requestedScreen = false
        }
        lastScreenPreflight = current
        return current
    }

    /// The actual passive OS preflight reading, without the process-local
    /// successful-capture fallback. Request handling uses this to distinguish
    /// a fresh grant from a retry of an already-enabled toggle.
    @MainActor static var rawScreenGranted: Bool { screenPreflight() }

    /// Effective capture availability for passive status and automatic work.
    /// An explicit probe is considered separately by screenCaptureAttemptAllowed.
    @MainActor static var screenCaptureAllowed: Bool {
        let raw = screenPreflight()
        let enabled = raw || screenCaptureVerified
        return enabled && screenConsent.captureAllowed && !screenCaptureValidationRequired
    }
    @MainActor static func screenCaptureAttemptAllowed(probe: Bool = false) -> Bool {
        // Always sample preflight first: a sustained off/on transition must
        // clear suppression even when the previous capture was denied.
        let validated = screenCaptureAllowed
        let explicit = probe || screenCaptureProbePending
        let retryReady = explicit || (screenCaptureRetryAfter.map { Date() >= $0 } ?? true)
        return (screenConsent.captureAllowed || probe) && retryReady && (validated || explicit)
    }

    /// Explicit user intent may authorize one attempt when preflight is stale.
    /// The pending flag is consumed by beginScreenCapture, never by a refresh.
    /// Retrying an already-enabled toggle keeps validation required until a
    /// real capture succeeds; a fresh OS grant has separate transition handling.
    @MainActor static func requestScreenCaptureProbe() {
        screenConsent.retry()
        lastCaptureFailure = nil
        screenCaptureProbePending = true
        screenCaptureRetryAfter = nil
    }
    @MainActor static var screenCaptureBackoffActive: Bool {
        screenCaptureRetryAfter.map { Date() < $0 } ?? false
    }

    /// Serialize SCShareableContent/SCStream attempts across the live voice
    /// feed, proactive vision and one-shot request context. Without this, two
    /// callers can both pass the preflight check and trigger competing sheets.
    @MainActor static func beginScreenCapture(probe: Bool = false) -> Bool {
        guard screenCaptureAttemptAllowed(probe: probe), !screenCaptureStarting else { return false }
        screenCaptureProbePending = false
        screenCaptureRetryAfter = nil
        screenCaptureStarting = true
        return true
    }
    @MainActor static func endScreenCapture() { screenCaptureStarting = false }
    @MainActor static func screenCaptureSucceeded() {
        lastCaptureFailure = nil
        screenCaptureVerified = true
        screenCaptureValidationRequired = false
        screenCaptureProbePending = false
        screenCaptureRetryAfter = nil
        screenRevocationPending = false
        // A real capture is stronger evidence than a lagging preflight result.
        screenConsent.retry()
    }

    @MainActor static func captureFailed(_ error: Error) {
        // Local validation failures (for example, an ambiguous window) say
        // nothing about OS consent. Do not exclude them from the wrapper, but
        // do not let them rewrite the process-wide permission state here.
        screenCaptureProbePending = false
        lastCaptureFailure = String(error.localizedDescription.prefix(500))
        if error is RuntimeError {
            screenCaptureRetryAfter = Date().addingTimeInterval(2)
            return
        }
        // Screen CaptureKit can report a refused grant as userDeclined or as
        // failedToStart/missingEntitlements depending on the macOS version and
        // whether a request was made first. Pause those permission failures
        // rather than letting the feed loop present the same prompt repeatedly.
        let code = (error as NSError).code
        if code == -3801 || code == -3802 || code == -3803 {
            screenCaptureVerified = false
            screenCaptureValidationRequired = true
            screenCaptureRetryAfter = nil
            screenConsent.denied()
        } else {
            // Other capture failures get a bounded backoff, not a false consent
            // denial. This also prevents a tight retry loop after a transient
            // stream/window error while preserving a previous valid grant.
            screenCaptureRetryAfter = Date().addingTimeInterval(2)
        }
    }

    /// Execute one capture attempt without holding the main actor during AX,
    /// screenshot or OCR work. Every exit releases the shared attempt marker.
    static func withScreenCaptureAttempt<T>(probe: Bool = false, _ body: () async throws -> T) async throws -> T {
        guard await beginScreenCapture(probe: probe) else { throw ScreenCaptureBusy() }
        do {
            let result = try await body()
            await endScreenCapture()
            return result
        } catch {
            if !(error is CancellationError), !(error is ScreenCaptureBusy) {
                await captureFailed(error)
            }
            await endScreenCapture()
            throw error
        }
    }

    var title: String { switch self { case .microphone: return "Microphone"; case .screen: return "Screen recording"; case .accessibility: return Self.scoped ? "App control" : "Accessibility" } }
    var icon: String { switch self { case .microphone: return "mic"; case .screen: return "display"; case .accessibility: return "accessibility" } }
    var detail: String { switch self { case .microphone: return "For voice instructions"; case .screen: return "To understand your front window"; case .accessibility: return Self.scoped ? "System & App Protection Override · choose apps" : "To interact with applications" } }
    @MainActor var granted: Bool {
        switch self {
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .screen:
            // Permission presence for the settings UI. Use rawScreenGranted
            // when the actual OS toggle matters; the successful-capture
            // fallback merely avoids a stale-preflight status flicker.
            return Self.screenPreflight() || Self.screenCaptureVerified
        case .accessibility: return Self.systemControl
        }
    }
    @MainActor func request(target: pid_t? = nil) async {
        // If the OS grant is on but capture was denied, an explicit Grant is
        // still the user's opportunity to retry that capture.
        let rawGranted = self == .screen ? Self.rawScreenGranted : granted
        guard !rawGranted || (self == .screen && !Self.screenCaptureAllowed) else { return }
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
            else { openSettings() }
        case .screen:
            if Self.rawScreenGranted {
                // The OS toggle is already present, but a previous capture may
                // have failed. Arm one fresh attempt without calling the
                // permission API again or claiming that capture succeeded.
                Self.requestScreenCaptureProbe()
                return
            }
            Self.screenConsent.retry()
            Self.screenCaptureRetryAfter = nil
            var requestReturned = false
            if !Self.requestedScreen {
                Self.requestedScreen = true
                requestReturned = CGRequestScreenCaptureAccess()
            }
            // A request can return before preflight observes the grant. Keep
            // one explicit probe, but never turn that return value into a
            // second competing permission request.
            if Self.rawScreenGranted || requestReturned {
                // The request return value can itself be stale. It authorizes
                // one probe, but does not erase a previous capture-validation
                // failure; only a real capture or sustained off/on transition
                // clears that state.
                Self.requestScreenCaptureProbe()
                return
            }
            Self.screenCaptureProbePending = false
            openSettings()
        case .accessibility:
            if let target, Self.canControl(target, prompt: true) { return }
            if target == nil {
                if Self.scoped {
                    guard let targetKey = Self.targetKey, let all = Self.allApplicationsTarget() else {
                        openSettings(); return
                    }
                    let options: [String: Any] = [
                        targetKey: all,
                        kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
                    ]
                    _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
                } else {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                }
            }
            if !granted { openSettings() }
        }
    }
    @MainActor func openSettings() {
        let pane: String
        switch self { case .microphone: pane = "Privacy_Microphone"; case .screen: pane = "Privacy_ScreenCapture"; case .accessibility: pane = "Privacy_Accessibility" }
        let workspace = NSWorkspace.shared
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: "com.apple.systempreferences")
        for section in ["com.apple.preference.security", "com.apple.settings.PrivacySecurity.extension"] {
            guard let url = URL(string: "x-apple.systempreferences:\(section)?\(pane)"),
                  workspace.open(url) else { continue }
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.activate(options: [])
            return
        }
        if let app = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            workspace.open(app)
        }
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
    let revision: ContextRevision?
    var candidates: [DecisionCandidate] { targets.map { .init(id: $0.id, kind: $0.kind, label: $0.label) } }

    init(text: String, targets: [DesktopTarget], image: Data?, revision: ContextRevision? = nil) {
        self.text = text; self.targets = targets; self.image = image; self.revision = revision
    }
}
enum Desktop {
    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &raw) == .success ? raw : nil
    }
    static func string(_ e: AXUIElement, _ key: String) -> String { attribute(e, key) as? String ?? "" }
    /// The AX window number is the Core Graphics window ID used by SCWindow.
    /// It lets capture follow the focused window even when its title is empty
    /// or another window has the same title.
    static func windowID(_ element: AXUIElement) -> CGWindowID? {
        guard let number = attribute(element, "AXWindowNumber") as? NSNumber,
              number.uint32Value > 0 else { return nil }
        return number.uint32Value
    }
    private static let pressRoles = ["AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuButton", "AXPopUpButton", "AXDisclosureTriangle", "AXTab"]
    private static let textRoles = ["AXTextField", "AXTextArea", "AXComboBox"]
    private static func targetLabel(_ node: AXUIElement) -> String {
        let labels = [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute, "AXIdentifier"].map { string(node, $0) }
        if let label = labels.first(where: { !$0.isEmpty }) { return label }
        if textRoles.contains(string(node, kAXRoleAttribute)), (attribute(node, kAXFocusedAttribute) as? Bool) == true {
            return "Focused text field"
        }
        return ""
    }
    static func focusedWindow(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let raw = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }
    /// Follow a public video link only in the focused browser's requested results.
    /// No DOM scripting, simulated keystrokes or model-generated URLs.
    @MainActor static func openVideo(in browser: URL, query: String, allowControl: Bool) async throws -> String {
        let fallback = "Video results opened. Select a video to play."
        guard allowControl else { return fallback }
        var expected: pid_t?
        for _ in 0..<22 {
            try await Task.sleep(nanoseconds: 250_000_000)
            guard let app = NSWorkspace.shared.frontmostApplication,
                  app.bundleURL?.resolvingSymlinksInPath() == browser else {
                if expected != nil { return fallback }
                continue
            }
            let pid = app.processIdentifier
            if let expected, expected != pid { return fallback }
            guard Access.canControl(pid) else {
                return "Results opened. Allow control of \(app.localizedName ?? "your browser") to select a video."
            }
            expected = pid
            guard let window = focusedWindow(pid) else { continue }
            guard let link = await findVideo(window: window, pid: pid, query: query) else { continue }
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let current = focusedWindow(pid), CFEqual(current, window),
                  Access.canControl(pid) else { return fallback }
            _ = try await NSWorkspace.shared.open([link], withApplicationAt: browser,
                                                  configuration: NSWorkspace.OpenConfiguration())
            return try await followPlayback(link, pid: pid)
        }
        return fallback
    }

    private static func address(_ element: AXUIElement, _ key: String) -> URL? {
        guard let value = attribute(element, key) else { return nil }
        if let url = value as? URL { return url }
        if let text = value as? String { return URL(string: text) }
        return nil
    }

    private struct Player {
        let document: AXUIElement
        let button: AXUIElement
        let state: VideoDestination.PlayerState
    }

    // Re-observe the selected video after navigation. Only press a verified
    // play control once, never send a blind space key or toggle a playing video.
    @MainActor private static func followPlayback(_ video: URL, pid: pid_t) async throws -> String {
        var pressed = false
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 300_000_000)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  Access.canControl(pid) else { break }
            guard let window = focusedWindow(pid),
                  let player = await findPlayer(window, video: video) else { continue }
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  Access.canControl(pid), let current = focusedWindow(pid), CFEqual(current, window),
                  address(window, "AXDocument").map({ VideoDestination.watch($0) == video }) ?? true,
                  let document = address(player.document, "AXURL") ?? address(window, "AXDocument"),
                  let fresh = VideoDestination.playerState(document: document, expected: video,
                                                          button: targetLabel(player.button)),
                  fresh == player.state else { continue }
            if fresh == .playing { return "The video player shows playback is active." }
            guard !pressed, (attribute(player.button, kAXEnabledAttribute) as? Bool) != false else { continue }
            pressed = true
            if AXUIElementPerformAction(player.button, kAXPressAction as CFString) != .success { break }
        }
        return "I opened the video link but couldn’t verify playback."
    }

    private static func findPlayer(_ window: AXUIElement, video: URL) async -> Player? {
        let deadline = Date().addingTimeInterval(0.6)
        var stack: [(AXUIElement, AXUIElement?)] = [(window, nil)]
        var visited = 0
        while let (node, parent) = stack.popLast(), visited < 1500, Date() < deadline {
            if Task.isCancelled { return nil }
            visited += 1
            let role = string(node, kAXRoleAttribute)
            var page = parent
            if role == "AXWebArea" {
                guard let url = address(node, "AXURL") ?? address(window, "AXDocument"),
                      VideoDestination.watch(url) == video else { continue }
                page = node
            } else if let page, role == "AXButton",
                      let state = VideoDestination.playerState(document: video, expected: video, button: targetLabel(node)) {
                return Player(document: page, button: node, state: state)
            }
            let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            for child in children.prefix(300).reversed() { stack.append((child, page)) }
        }
        return nil
    }

    // Look only in the requested web origin. Never use a generated path,
    // page script, credentials or a global keyboard event for account reads.
    @MainActor static func readSection(browser: URL, host: String, section: String) async throws -> String {
        let deadline = Date().addingTimeInterval(12)
        var navigated = false
        var expected: pid_t?
        var lastText = ""
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 350_000_000)
            guard let app = NSWorkspace.shared.frontmostApplication,
                  app.bundleURL?.resolvingSymlinksInPath() == browser else {
                if expected != nil { throw CancellationError() }
                continue
            }
            let pid = app.processIdentifier
            guard expected == nil || expected == pid, Access.canControl(pid) else {
                throw RuntimeError.message("Allow control of the selected browser to read the page.")
            }
            expected = pid
            guard let window = focusedWindow(pid),
                  let page = await readPage(window: window, host: host, section: section) else { continue }
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let current = focusedWindow(pid), CFEqual(window, current), Access.canControl(pid),
                  let url = address(page.area, "AXURL") ?? address(window, "AXDocument"),
                  url == page.url, address(window, "AXDocument").map({ $0 == url }) ?? true else { continue }
            if SiteSection.matches(url, host: host, section: section) {
                if !page.text.isEmpty && lastText == page.text { return page.text }
                lastText = page.text
            } else if !navigated, let link = page.link, let target = address(link, "AXURL"),
                      target.query == nil, target.fragment == nil,
                      SiteSection.matches(target, host: host, section: section) {
                navigated = true
                guard AXUIElementPerformAction(link, kAXPressAction as CFString) == .success else { break }
            }
        }
        throw RuntimeError.message("I couldn’t verify “" + section + "” on " + host + ". Check that you’re signed in and the page is visible.")
    }

    private struct WebPage {
        let area: AXUIElement
        let url: URL
        var link: AXUIElement?
        var text: String = ""
    }
    private static func readPage(window: AXUIElement, host: String, section: String) async -> WebPage? {
        let deadline = Date().addingTimeInterval(1.3)
        var stack: [(AXUIElement, Bool)] = [(window, false)]
        var result: WebPage?
        var reading = false
        var visited = 0
        while let (node, inside) = stack.popLast(), visited < 1600, Date() < deadline {
            if Task.isCancelled { return nil }
            visited += 1
            let role = string(node, kAXRoleAttribute)
            var within = inside
            if role == "AXWebArea" {
                guard result == nil, !inside, let url = address(node, "AXURL") ?? address(window, "AXDocument"),
                      SiteSection.matches(url, host: host) else { continue }
                result = WebPage(area: node, url: url)
                within = true
                reading = SiteSection.matches(url, host: host, section: section)
            } else if inside && reading && role == "AXStaticText" {
                let text = string(node, kAXValueAttribute)
                if !text.isEmpty { result?.text += String(text.prefix(300)) + "\n" }
                if (result?.text.count ?? 0) >= 4500 { break }
            } else if inside && !reading && role == "AXLink", let link = address(node, "AXURL"),
                      link.query == nil, link.fragment == nil,
                      SiteSection.matches(link, host: host, section: section),
                      targetLabel(node).localizedCaseInsensitiveContains(section) {
                result?.link = node
                break
            }
            let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            for child in children.prefix(300).reversed() { stack.append((child, within)) }
        }
        return result
    }

    private static func findVideo(window: AXUIElement, pid: pid_t, query: String) async -> URL? {
        let document = address(window, "AXDocument")
        let deadline = Date().addingTimeInterval(0.55)
        var stack: [(AXUIElement, Bool)] = [(window, false)]
        var visited = 0
        while let (node, inResults) = stack.popLast(), visited < 1200, Date() < deadline {
            if Task.isCancelled { return nil }
            visited += 1
            if visited.isMultiple(of: 24) {
                await Task.yield()
                if await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier != pid }) { return nil }
            }
            let role = string(node, kAXRoleAttribute)
            var matched = inResults
            if role == "AXWebArea" {
                guard let url = address(node, "AXURL") ?? document, VideoDestination.isResults(url, for: query)
                    else { continue }
                // Browser chrome can contain hundreds of controls before the
                // results. Prefer the document link index when it is available.
                if let links = attribute(node, "AXLinks") as? [AXUIElement] {
                    for item in links.prefix(100) {
                        guard !Task.isCancelled, Date() < deadline else { return nil }
                        if let link = address(item, "AXURL"), let watch = VideoDestination.watch(link) {
                            return watch
                        }
                    }
                }
                matched = true
            } else if matched && role == "AXLink", let url = address(node, "AXURL"),
                      let video = VideoDestination.watch(url) { return video }
            let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
            for child in children.prefix(300).reversed() { stack.append((child, matched)) }
        }
        return nil
    }

    @MainActor
    static func collect(pid: pid_t, withVision: Bool, includeScreen: Bool, allowScreen: Bool, allowAX: Bool, liveObservation: ScreenObservation? = nil, probeScreen: Bool = false) async throws -> DesktopContext {
        guard includeScreen else { return DesktopContext(text: "Screen context not enabled by user.", targets: [], image: nil) }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, pid != ProcessInfo.processInfo.processIdentifier else {
            throw RuntimeError.message("No other application is focused. Switch to the application you want to use.")
        }
        let allowed = allowAX && Access.canControl(pid)
        let screenAllowed = allowScreen && Access.screenCaptureAttemptAllowed(probe: probeScreen)
        let appName = app.localizedName ?? "Unknown"
        // Nonisolated async work runs on the generic executor and inherits
        // cancellation from the caller. Only publish a still-current result.
        let context = try await gather(pid: pid, appName: appName, withVision: withVision, allowAX: allowAX,
                                       allowed: allowed, allowScreen: allowScreen, screenAllowed: screenAllowed,
                                       liveObservation: liveObservation, probeScreen: probeScreen)
        try Task.checkCancellation()
        return context
    }

    // Accessibility traversal, screenshot capture and OCR all stay off the main
    // thread; only permission checks and UI updates run on the main actor.
    private static func gather(pid: pid_t, appName: String, withVision: Bool, allowAX: Bool, allowed: Bool,
                               allowScreen: Bool, screenAllowed: Bool,
                               liveObservation: ScreenObservation?, probeScreen: Bool) async throws -> DesktopContext {
        var rows: [String] = ["Application: \(appName)"]
        var targets: [DesktopTarget] = []
        // Electron-based apps keep their web-content accessibility tree off
        // until an assistive client asks for it. Ask once before traversal;
        // apps that ignore the attribute simply keep their native tree.
        if allowed {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),
                                         "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        let window = allowed ? focusedWindow(pid) : nil
        let activeTitle = window.map { string($0, kAXTitleAttribute) } ?? liveObservation?.title ?? ""
        // Never borrow a live window identity when an Accessibility window is
        // present but does not expose its own ID. A unique title fallback is
        // safer than attaching another window's frame revision.
        let activeWindowID = window.flatMap { Desktop.windowID($0) } ??
            (window == nil ? liveObservation?.windowID : nil)
        if !allowAX { rows.append("Accessibility is disabled in Slipstream.") }
        else if !allowed { rows.append("Accessibility permission not granted; computer actions unavailable until granted in System Settings.") }
        else if window == nil { rows.append("No accessible focused window; activate the target app.") }
        if let window {
            rows.append("Window: \(string(window, kAXTitleAttribute).prefix(160))")
            let rowsBeforeWalk = rows.count
            var deadline = Date().addingTimeInterval(1.2)
            var visited = 0
            func visit(_ node: AXUIElement, depth: Int) {
                guard Date() < deadline, !Task.isCancelled, depth <= 12, visited < 400, targets.count < 60 else { return }
                visited += 1
                let role = string(node, kAXRoleAttribute)
                let subrole = string(node, kAXSubroleAttribute)
                if subrole == "AXSecureTextField" || role == "AXSecureTextField" { return }
                let canAct = pressRoles.contains(role) || textRoles.contains(role)
                let label = canAct || role == "AXStaticText" ? targetLabel(node) : ""
                if role == "AXStaticText" {
                    let value = label.isEmpty ? string(node, kAXValueAttribute) : label
                    if !value.isEmpty { rows.append("Text: \(value.prefix(180))") }
                }
                if canAct {
                    var actions: CFArray?
                    AXUIElementCopyActionNames(node, &actions)
                    let enabled = (attribute(node, kAXEnabledAttribute) as? Bool) ?? true
                    var settable: DarwinBoolean = false
                    AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &settable)
                    let kind: ActionKind? = enabled && textRoles.contains(role) && settable.boolValue ? .setText :
                        enabled && pressRoles.contains(role) && (actions as? [String] ?? []).contains(kAXPressAction) ? .press : nil
                    if let kind, !label.isEmpty {
                        let id = targets.count + 1
                        targets.append(DesktopTarget(id: id, element: node, kind: kind, label: String(label.prefix(160)), pid: pid, window: window))
                        let selected = (attribute(node, kAXSelectedAttribute) as? Bool).map { " selected=\($0)" } ?? ""
                        let checked = role == "AXCheckBox" ? " value=\(attribute(node, kAXValueAttribute) as? NSNumber ?? 0)" : ""
                        rows.append("Target \(id) [\(kind.rawValue)]: \(label.prefix(160))\(selected)\(checked)")
                    }
                }
                for child in (attribute(node, kAXChildrenAttribute) as? [AXUIElement] ?? []) { visit(child, depth: depth + 1) }
            }
            visit(window, depth: 0)
            try Task.checkCancellation()
            // Apps that build their accessibility tree only after an
            // assistive client asks for it (AXManualAccessibility above)
            // legitimately expose nothing on the first walk. Give the tree a
            // brief chance to appear before reporting a control-free window.
            if targets.isEmpty && rows.count == rowsBeforeWalk, allowed {
                for _ in 0..<6 {
                    try Task.checkCancellation()
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    deadline = Date().addingTimeInterval(1.2)
                    visited = 0
                    visit(window, depth: 0)
                    if !targets.isEmpty { break }
                }
            }
        }
        if allowed && window != nil && targets.isEmpty { rows.append("No enabled supported accessibility controls exposed by this window.") }
        // Hash only the accessible snapshot, before OCR is appended. The
        // signature is process-local metadata; it is never persisted or sent
        // to the model as authority to act.
        var hasher = Hasher()
        hasher.combine(rows)
        let accessibilitySignature = hasher.finalize()
        var revisionFrameID: UInt64?
        var revisionStreamID: UUID?
        if let liveObservation, liveObservation.pid == pid, liveObservation.title == activeTitle,
                   liveObservation.windowID == activeWindowID {
            revisionFrameID = liveObservation.frameID
            revisionStreamID = liveObservation.streamID
        }
        var png: Data?
        if screenAllowed {
            do {
                try Task.checkCancellation()
                // LiveScreen supplies only its current stream observation.
                // Do not age out a static window's latest frame: continuous
                // capture keeps that observation current even without changes.
                if let liveObservation, liveObservation.pid == pid, liveObservation.title == activeTitle,
                   liveObservation.windowID == activeWindowID {
                    rows.append("OCR: \(liveObservation.text)")
                    return DesktopContext(text: String(rows.joined(separator: "\n").prefix(12_000)), targets: targets, image: withVision ? liveObservation.image : nil,
                                          revision: ContextRevision(screenFrameID: revisionFrameID, accessibilitySignature: accessibilitySignature, screenStreamID: revisionStreamID))
                }
                // A one-shot screenshot has no live stream/frame identity.
                // Do not carry forward an older live observation's identifiers
                // when the capture falls back to a new screenshot.
                revisionFrameID = nil
                revisionStreamID = nil
                let image = try await Access.withScreenCaptureAttempt(probe: probeScreen) { () async throws -> CGImage? in
                    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    try Task.checkCancellation()
                    let candidates = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
                    // Tiny helper surfaces are not the window the user is reading.
                    let visible = candidates.filter { $0.frame.width >= 80 && $0.frame.height >= 80 }
                    let title = window.map { string($0, kAXTitleAttribute) } ?? liveObservation?.title ?? ""
                    let byID = activeWindowID.flatMap { id in visible.filter { $0.windowID == id } }
                    let byTitle = title.isEmpty ? [] : visible.filter { $0.title == title }
                    // Hybrid apps expose several layer-0 windows, so when
                    // nothing disambiguates, read the largest visible window
                    // instead of refusing to look at all.
                    let ranked = visible.sorted { $0.frame.width * $0.frame.height > $1.frame.width * $1.frame.height }
                    guard let candidate = byID?.first ?? byTitle.first ?? ranked.first else { return nil }
                    let config = SCStreamConfiguration()
                    let scale = min(1, 1280 / max(1, candidate.frame.width))
                    config.width = max(1, Int(candidate.frame.width * scale))
                    config.height = max(1, Int(candidate.frame.height * scale)); config.showsCursor = false
                    let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: candidate), configuration: config)
                    await Access.screenCaptureSucceeded()
                    return image
                }
                guard let image else {
                    rows.append("Could not identify a capturable window of \(appName); using accessible controls only.")
                    return DesktopContext(text: String(rows.joined(separator: "\n").prefix(12_000)), targets: targets, image: nil,
                                          revision: ContextRevision(screenFrameID: nil, accessibilitySignature: accessibilitySignature, screenStreamID: nil))
                }
                try Task.checkCancellation()
                let ocr = VNRecognizeTextRequest(); ocr.recognitionLevel = .fast
                try VNImageRequestHandler(cgImage: image).perform([ocr])
                let recognized = (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                rows.append("OCR: \(recognized.prefix(6000))")
                if withVision { png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) }
            } catch is CancellationError { throw CancellationError() }
            catch is ScreenCaptureBusy {
                rows.append("Window capture is already being prepared; using accessible controls only.")
            }
            catch {
                try Task.checkCancellation()
                rows.append("Window capture unavailable (\(error.localizedDescription.prefix(160))); using accessible controls only.")
            }
        } else if allowScreen { rows.append("Screen recording permission not granted.") }
        return DesktopContext(text: String(rows.joined(separator: "\n").prefix(12_000)), targets: targets, image: png,
                              revision: ContextRevision(screenFrameID: revisionFrameID, accessibilitySignature: accessibilitySignature, screenStreamID: revisionStreamID))
    }
    private static func axPoint(_ value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        guard AXValueGetType(axValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func axSize(_ value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        guard AXValueGetType(axValue) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
        return size
    }

    /// Whether a point is in an active CoreGraphics display. AX positions and
    /// CGEvent coordinates use the global top-left Quartz space; AppKit's
    /// NSScreen.frame uses a different origin and is not used for this check.
    static func isDisplayPoint(_ point: CGPoint) -> Bool {
        guard point.x.isFinite, point.y.isFinite else { return false }
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success,
              Int(count) <= displays.count else { return false }
        return displays[0..<Int(count)].contains { CGDisplayBounds($0).contains(point) }
    }

    /// Center of the current AX control in CoreGraphics screen coordinates.
    /// No window-center fallback: a missing bound must never become a blind click.
    static func pointerCenter(for target: DesktopTarget) -> CGPoint? {
        guard let origin = axPoint(attribute(target.element, kAXPositionAttribute)),
              let size = axSize(attribute(target.element, kAXSizeAttribute)) else { return nil }
        let point = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        guard size.width > 0, size.height > 0, isDisplayPoint(point) else { return nil }
        return point
    }

    static func isStillValid(_ target: DesktopTarget) -> Bool {
        let role = string(target.element, kAXRoleAttribute)
        guard !role.isEmpty, role != "AXSecureTextField", string(target.element, kAXSubroleAttribute) != "AXSecureTextField",
              (attribute(target.element, kAXEnabledAttribute) as? Bool) != false else { return false }
        let label = targetLabel(target.element)
        return String(label.prefix(160)) == target.label
    }
    @MainActor static func execute(_ target: DesktopTarget, proposal: Proposal) throws -> ActionEvidence {
        guard Access.canControl(target.pid),
              let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated,
              let currentWindow = focusedWindow(target.pid), CFEqual(currentWindow, target.window),
              string(target.element, kAXSubroleAttribute) != "AXSecureTextField",
              string(target.element, kAXRoleAttribute) != "AXSecureTextField",
              (attribute(target.element, kAXEnabledAttribute) as? Bool) != false else {
            throw RuntimeError.message("The target changed or permission was revoked. Ask again.")
        }
        let role = string(target.element, kAXRoleAttribute)
        guard proposal.action == target.kind,
              (proposal.action == .press && pressRoles.contains(role)) ||
              (proposal.action == .setText && textRoles.contains(role)) else {
            throw RuntimeError.message("The action is no longer available.")
        }
        let currentLabel = targetLabel(target.element)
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
