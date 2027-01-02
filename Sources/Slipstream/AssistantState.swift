import AppKit
import AVFoundation
import SwiftUI
import ServiceManagement
import SlipstreamCore

@MainActor final class AssistantState: ObservableObject {
    let hardware = MacHardware()
    let runtime = LocalRuntime()
    @Published var profile: ModelProfile
    @Published var installedModels: Set<String> = []
    @Published var whisperReady = false
    @Published var ready = false
    @Published var installing = false
    @Published var installStatus = ""
    @Published var progress: Double?
    @Published var installError = ""
    @Published var phase = "idle"
    @Published var bubblePresentation = 0
    /// True only when the user explicitly opens Slipstream (shortcut, menu or dock)
    /// or focuses the prompt themselves. Background voice/approval bubbles never take keyboard focus.
    @Published var focusPromptOnPresentation = false
    @Published var prompt = ""
    /// Distinguishes a transcript-filled prompt from a separately typed draft.
    /// A new spoken turn may replace the former, but never the latter.
    var promptFromTranscription = false
    @Published var submissionError = ""
    @Published var response = "" {
        didSet { if !response.isEmpty && oldValue != response { lastResponseAt = Date() } }
    }
    private(set) var lastResponseAt = Date.distantPast
    private var expectedActivationBundleID: String?
    private var expectedActivationUntil = Date.distantPast

    /// True when a frontmost-app change is the app our own workspace action
    /// just opened. The result bubble must survive that activation.
    func consumeExpectedActivation(_ app: NSRunningApplication) -> Bool {
        guard let bundle = app.bundleIdentifier, bundle == expectedActivationBundleID,
              Date() < expectedActivationUntil else { return false }
        expectedActivationBundleID = nil
        expectedActivationUntil = .distantPast
        return true
    }
    @Published var includeScreen: Bool {
        didSet {
            guard oldValue != includeScreen else { return }
            UserDefaults.standard.set(includeScreen, forKey: "windowContext")
            stopProactiveVision()
            if !includeScreen {
                stopWindowFeed()
                if phase != "idle" { cancel() }
            } else if activeListening { startWindowFeed(id: listeningID) }
            updateProactiveVision()
        }
    }
    @Published var pending: Proposal?
    @Published var pendingTarget: DesktopTarget?
    private var pendingContextRevision: ContextRevision?
    @Published var lastPID: pid_t? {
        didSet {
            if oldValue != lastPID {
                streamingWindow = false; liveScreen.stop()
                if activeListening && windowFeed == nil { startWindowFeed(id: listeningID) }
                if let pid = lastPID, let app = NSRunningApplication(processIdentifier: pid) {
                    memory.recordEvent("Focus: \(app.localizedName ?? "Unknown app")")
                }
                updateProactiveVision()
            }
        }
    }
    @Published var appearance: String { didSet { UserDefaults.standard.set(appearance, forKey: "appearance"); applyAppearance() } }
    @Published var shortcut: String { didSet { UserDefaults.standard.set(shortcut, forKey: "shortcut") } }
    @Published var useMicrophone: Bool { didSet { UserDefaults.standard.set(useMicrophone, forKey: "useMicrophone") } }
    @Published var useScreen: Bool {
        didSet {
            guard oldValue != useScreen else { return }
            UserDefaults.standard.set(useScreen, forKey: "useScreen")
            stopProactiveVision()
            updateProactiveVision()
        }
    }
    @Published var useAccessibility: Bool { didSet { UserDefaults.standard.set(useAccessibility, forKey: "useAccessibility") } }
    @Published private(set) var grantedAccess = Set<Access>()
    @Published private(set) var permissionTarget: pid_t?
    private var permissionBundle: String?
    @Published private(set) var requestingAccess: Access?
    private var warming = false

    var onPrivacyVisit: ((Access) -> Void)?
    @Published var setupPage = 0
    @Published var settingsTab = "General"

    func selectControlTarget(_ bundleID: String) {
        permissionBundle = bundleID
        resolvePermissionTarget()
    }

    private func resolvePermissionTarget() {
        guard let bundleID = permissionBundle else { return }
        if let pid = permissionTarget, let current = NSRunningApplication(processIdentifier: pid),
           !current.isTerminated, current.bundleIdentifier == bundleID { return }
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { !$0.isTerminated && $0.activationPolicy == .regular }?.processIdentifier
        if permissionTarget != pid { permissionTarget = pid }
    }

    func samplePermission(_ access: Access) -> Bool {
        if access == .accessibility { resolvePermissionTarget() }
        // Keep the published permission state tied to the OS grant so the
        // toggle does not remain off after the user grants Screen Recording.
        // The guide still waits for a real capture validation before calling
        // screen capture successful; a raw toggle is not capture evidence.
        let granted = access == .screen ? Access.screen.granted : access.granted
        let allowed = granted || (access == .accessibility && Access.canControl(permissionTarget))
        if grantedAccess.contains(access) != allowed {
            if allowed { grantedAccess.insert(access) } else { grantedAccess.remove(access) }
        }
        return access == .screen ? Access.screenCaptureAllowed : allowed
    }

    func openPrivacy(_ access: Access) {
        onPrivacyVisit?(access)
        access.openSettings()
    }

    func settingsOpened() {
        if let pid = lastPID, let app = NSRunningApplication(processIdentifier: pid),
           app.bundleIdentifier != "com.apple.systempreferences" {
            permissionBundle = app.bundleIdentifier
            permissionTarget = pid
        }
        refreshAccess()
    }

    func refreshAccess(after _: Access? = nil) {
        // Refreshing is passive. It neither grants permission nor clears a
        // denial by itself. An explicit Grant/listening action or a sustained
        // off/on OS grant transition is required before capture can resume.
        let hadMic = grantedAccess.contains(.microphone)
        updateAccess()
        if hadMic && !grantedAccess.contains(.microphone) && activeListening { stopActiveListening() }
        let captureUnavailable = !Access.screenCaptureAttemptAllowed() &&
            !(Access.screenCaptureAllowed && Access.screenCaptureBackoffActive)
        if (!useScreen || captureUnavailable) && windowFeed != nil {
            stopWindowFeed()
        }
        if activeListening && windowFeed == nil { startWindowFeed(id: listeningID) }
        updateProactiveVision()
    }

    private func updateAccess() {
        resolvePermissionTarget()
        var current = Set(Access.allCases.filter { access in
            access == .screen ? Access.screen.granted : access.granted
        })
        if Access.canControl(permissionTarget) { current.insert(.accessibility) }
        if current != grantedAccess { grantedAccess = current }
    }
    @Published var loginStatus = SMAppService.mainApp.status == .enabled
    @Published var notice = ""
    var onShowSettings: (() -> Void)?
    var onShowSetup: (() -> Void)?
    var onReady: (() -> Void)?
    var installTask: Task<Void, Never>?
    var work: Task<Void, Never>?
    private var generation = UUID()
    private var execution: ExecutionSession?
    private var taskPID: pid_t?
    private var perception: Task<Void, Never>?
    private let liveScreen = LiveScreen()
    private let pointerGuide = PointerGuide()
    private let proactiveScreen = LiveScreen()
    private var proactiveTask: Task<Void, Never>?
    private var proactiveRequest = UUID()
    private var proactiveHash: String?
    private var proactiveStarting = false
    @Published var liveWindow = UserDefaults.standard.bool(forKey: "liveWindow") {
        didSet {
            UserDefaults.standard.set(liveWindow, forKey: "liveWindow")
            if !liveWindow { stopWindowFeed() } else if activeListening { startWindowFeed(id: listeningID) }
        }
    }
    @Published var streamingWindow = false
    @Published var pendingSteps: [WorkspaceStep] = []
    @Published var runningWorkspace = false
    @Published var routingStatus = ""
    @Published var pointerLocation: String?
    @Published var diagnostic: String?
    private var windowFeed: Task<Void, Never>?
    private var screenContextTask: Task<Void, Never>?
    private var screenContextRequest = UUID()
    private var inferredSteps = false
    private var controlAccess = false
    private(set) var contextualRequest = false
    private var bookingRequest = false
    private var gameRequest = false
    @Published private(set) var bookingDetails: [String] = []
    @Published private(set) var pendingVisualGame: PendingVisualGameAction?

    private func stopWindowFeed() {
        windowFeed?.cancel(); windowFeed = nil; streamingWindow = false
        streamingRequest = UUID(); screenContextRequest = UUID()
        streamingContextDirty = false
        streamingTask?.cancel(); streamingTask = nil
        screenContextTask?.cancel(); screenContextTask = nil
        liveScreen.onObservation = nil
        liveScreen.stop()
    }

    private func stopProactiveVision() {
        proactiveRequest = UUID()
        proactiveStarting = false
        proactiveTask?.cancel()
        proactiveTask = nil
        proactiveHash = proactiveScreen.latestHash
        proactiveScreen.onObservation = nil
        proactiveScreen.stop()
    }

    private func updateProactiveVision() {
        guard includeScreen, useScreen, profile.vision, Access.screenCaptureAttemptAllowed(),
              ready, !installing, !activeListening, phase == "idle", work == nil,
              windowFeed == nil else {
            stopProactiveVision()
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let window = Desktop.focusedWindow(app.processIdentifier) else {
            stopProactiveVision()
            return
        }
        let pid = app.processIdentifier
        let title = Desktop.string(window, kAXTitleAttribute)
        let windowID = Desktop.windowID(window)
        if proactiveScreen.isActive {
            if proactiveScreen.isCapturing(pid: pid, title: title, windowID: windowID) { return }
            stopProactiveVision()
        }
        guard !proactiveStarting else { return }
        proactiveStarting = true
        proactiveScreen.onObservation = { [weak self] observation in
            self?.scheduleProactiveVision(observation)
        }
        Task { [weak self] in
            defer { self?.proactiveStarting = false }
            guard let self, self.proactiveStarting,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            await self.proactiveScreen.start(pid: pid, title: title, vision: true, windowID: windowID)
        }
    }

    private func scheduleProactiveVision(_ observation: ScreenObservation) {
        guard includeScreen, useScreen, profile.vision, Access.screenCaptureAllowed,
              ready, !installing, !activeListening, phase == "idle", work == nil,
              pending == nil, prompt.isEmpty, response.isEmpty,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == observation.pid else { return }
        guard let previousHash = proactiveHash else {
            proactiveHash = observation.contentHash
            return
        }
        guard observation.contentHash != previousHash else { return }
        proactiveHash = observation.contentHash
        let request = UUID()
        let taskGeneration = generation
        proactiveRequest = request
        proactiveTask?.cancel()
        proactiveTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.proactiveRequest == request { self.proactiveTask = nil }
            }
            do {
                try await Task.sleep(nanoseconds: 1_500_000_000)
                try Task.checkCancellation()
                guard self.proactiveRequest == request, self.generation == taskGeneration,
                      self.phase == "idle", self.work == nil, self.pending == nil,
                      self.prompt.isEmpty,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == observation.pid,
                      let current = self.proactiveScreen.currentObservation(pid: observation.pid, title: observation.title),
                      current.contentHash == observation.contentHash else { return }
                let context = try await Desktop.collect(pid: current.pid, withVision: true,
                    includeScreen: true, allowScreen: true, allowAX: self.useAccessibility,
                    liveObservation: current)
                guard context.image != nil,
                      context.revision?.screenFrameID == current.frameID,
                      context.revision?.screenStreamID == current.streamID else { return }
                guard let suggestion = try? await self.runtime.understandScreen(model: self.profile.model, context: context),
                      !suggestion.isEmpty else { return }
                guard self.proactiveRequest == request, self.generation == taskGeneration,
                      self.phase == "idle", self.work == nil, self.pending == nil,
                      self.prompt.isEmpty, self.response.isEmpty, !self.activeListening,
                      self.windowFeed == nil,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == observation.pid,
                      let latest = self.proactiveScreen.currentObservation(pid: observation.pid, title: observation.title),
                      latest.contentHash == observation.contentHash else { return }
                self.response = suggestion
                self.onShowBubble?()
            } catch {
                // Proactive observations are best-effort and never interrupt a request.
            }
        }
    }

    private func handleLiveScreenObservation(_ observation: ScreenObservation, listeningID id: UUID) {
        guard listeningID == id, activeListening, liveWindow, includeScreen, useScreen,
              Access.screenCaptureAllowed, observation.pid == lastPID else { return }
        if !streamingWindow { streamingWindow = true }
        guard let turn = streamingTurn, !streamingText.isEmpty,
              phase == "idle", work == nil, pending == nil, pendingSteps.isEmpty else { return }
        // A new frame is new evidence, not a reason to reject the utterance.
        // Refresh an in-flight pass; a completed response should not be rerun
        // on every frame of an otherwise static screen.
        guard streamingTask != nil || screenContextTask != nil else { return }
        streamingContextDirty = true
    }

    private func currentLiveObservation() -> ScreenObservation? {
        guard liveWindow, includeScreen, useScreen, Access.screenCaptureAllowed,
              let pid = lastPID else { return nil }
        return liveScreen.currentObservation(pid: pid)
    }

    private func scheduleScreenContextRetry(turn: UUID, text: String, sessionID: UUID) {
        guard screenContextTask == nil else { return }
        let request = UUID()
        screenContextRequest = request
        screenContextTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.screenContextRequest == request { self.screenContextTask = nil }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, self.screenContextRequest == request,
                  self.listeningID == sessionID, self.activeListening,
                  self.streamingTurn == turn, self.streamingText == text,
                  self.phase == "idle", self.work == nil, self.pending == nil,
                  self.pendingSteps.isEmpty else { return }
            self.streamingContextDirty = false
            self.scheduleStreamingIntent(turn: turn, text: text, force: true)
        }
    }

    private func startWindowFeed(id: UUID) {
        guard activeListening, liveWindow, includeScreen, useScreen, useMicrophone, Access.microphone.granted,
              Access.screenCaptureAllowed || Access.screenCaptureAttemptAllowed() else { return }
        stopProactiveVision()
        windowFeed?.cancel()
        liveScreen.onObservation = { [weak self] observation in
            self?.handleLiveScreenObservation(observation, listeningID: id)
        }
        windowFeed = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.listeningID == id, self.activeListening else { return }
                guard self.liveWindow, self.useScreen, self.includeScreen,
                      self.useMicrophone, Access.microphone.granted else {
                    self.stopWindowFeed(); return
                }
                if !Access.screenCaptureAttemptAllowed() {
                    if Access.screenCaptureAllowed && Access.screenCaptureBackoffActive {
                        do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
                        continue
                    }
                    self.stopWindowFeed(); return
                }
                if let pid = self.lastPID, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                    let window = self.useAccessibility && Access.canControl(pid) ? Desktop.focusedWindow(pid) : nil
                    let title = window.map { Desktop.string($0, kAXTitleAttribute) } ?? ""
                    let windowID = window.flatMap { Desktop.windowID($0) }
                    await self.liveScreen.start(pid: pid, title: title, vision: self.profile.vision, windowID: windowID)
                    guard !Task.isCancelled, self.listeningID == id else { return }
                    self.streamingWindow = self.liveScreen.isStreaming
                } else {
                    self.liveScreen.stop(); self.streamingWindow = false
                }
                do { try await Task.sleep(nanoseconds: 600_000_000) } catch { return }
            }
        }
    }
    @Published var listenOnLaunch = LaunchListening.enabled(in: .standard) {
        didSet { UserDefaults.standard.set(listenOnLaunch, forKey: "listenOnLaunch") }
    }
    @Published var activeListening = false
    @Published var activeTranscript = ""
    @Published var inputLevel = 0.0
    @Published var listeningStatus = ""
    @Published var showListeningDock = UserDefaults.standard.object(forKey: "showListeningDock") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showListeningDock, forKey: "showListeningDock") }
    }
    @Published var requireWakePhrase = UserDefaults.standard.bool(forKey: "requireWakePhrase") {
        didSet { UserDefaults.standard.set(requireWakePhrase, forKey: "requireWakePhrase") }
    }
    private var pendingPlayback: (goal: String, until: Date)?
    var bubbleVisible = false {
        didSet { if !bubbleVisible { pendingPlayback = nil } }
    }
    var canHearDock: () -> Bool = { false }
    var onWorkspaceComplete: (() -> Void)?
    private var acceptsSpeech: Bool {
        VoiceActivation.acceptsDirectSpeech(expanded: bubbleVisible, docked: canHearDock(), requireWakePhrase: requireWakePhrase)
    }
    var onShowBubble: (() -> Void)?
    private var activeSpeech: ActiveSpeechSession?
    private var listeningTask: Task<Void, Never>?
    private var listeningID = UUID()
    private var streamingTask: Task<Void, Never>?
    private var streamingRequest = UUID()
    private var streamingContextDirty = false
    private var streamingTurn: UUID?
    private var streamingText = ""
    private var streamingSubmittedTurn: UUID?
    private var streamingSubmittedText = ""
    private var memory = ConversationMemory()
    func setPrompt(_ value: String) {
        prompt = value
        promptFromTranscription = false
        submissionError = ""
    }
    func clearConversation() {
        cancel(); memory.clear(); prompt = ""; promptFromTranscription = false
        response = ""; activeTranscript = ""; submissionError = ""
    }
    init() {
        let h = MacHardware(), defaults = UserDefaults.standard
        profile = ModelProfile.all.first { $0.id == defaults.string(forKey: "profile") } ??
            ModelProfile.recommended(ramGB: h.ram, freeGB: h.disk, appleSilicon: h.silicon) ?? .essential
        appearance = defaults.string(forKey: "appearance") ?? "System"
        shortcut = defaults.string(forKey:"shortcut") ?? "Option + Space"
        useMicrophone = defaults.object(forKey:"useMicrophone") as? Bool ?? true
        useScreen = defaults.object(forKey:"useScreen") as? Bool ?? true
        useAccessibility = defaults.object(forKey:"useAccessibility") as? Bool ?? true
        includeScreen = WindowContextPreference.read(defaults)
        pointerGuide.onLocation = { [weak self] point in
            self?.pointerLocation = point.map { Self.pointerText($0) }
        }
    }
    func applyAppearance() {
        NSApp.appearance = appearance == "System" ? nil : NSAppearance(named: appearance == "Dark" ? .darkAqua : .aqua)
    }
    func permissionEnabled(_ access: Access) -> Bool {
        switch access { case .microphone: return useMicrophone; case .screen: return useScreen; case .accessibility: return useAccessibility }
    }
    func permissionToggle(_ access: Access) -> Bool {
        permissionEnabled(access) && grantedAccess.contains(access)
    }
    private static func pointerText(_ point: CGPoint) -> String {
        String(format: "x %.0f, y %.0f", Double(point.x), Double(point.y))
    }
    private func recordFailure(stage: String, error: Error) {
        var details = "Stage: \(stage)\n\(error.localizedDescription)"
        if let captureFailure = Access.captureFailure, !details.contains(captureFailure) {
            details += "\nScreen capture: \(captureFailure)"
        }
        if let location = CGEvent(source: nil)?.location {
            details += "\nCursor: \(Self.pointerText(location))"
            pointerGuide.showCursor(at: location)
        }
        diagnostic = details
    }
    /// Ask macOS to prompt for control of one app and wait briefly for the
    /// answer. Only an explicit user request triggers the prompt.
    private func waitForControl(_ pid: pid_t, token: UUID) async -> Bool {
        if Access.canControl(pid) { return true }
        routingStatus = "Asking macOS for control"
        _ = Access.canControl(pid, prompt: true)
        for _ in 0..<24 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard generation == token else { return false }
            pointerGuide.showCursor()
            if Access.canControl(pid) { return true }
        }
        return Access.canControl(pid)
    }
    func setPermission(_ access: Access, enabled: Bool) {
        switch access { case .microphone: useMicrophone = enabled; case .screen: useScreen = enabled; case .accessibility: useAccessibility = enabled }
        if !enabled { if access == .microphone { stopActiveListening() }; cancel(); if access == .screen { stopWindowFeed() } }
        else {
            guard requestingAccess == nil else { return }
            if access == .screen && Access.rawScreenGranted && !Access.screenCaptureAllowed {
                // The OS toggle is already on, but this copy still needs a
                // capture validation. Arm exactly one explicit retry; do not
                // let the raw preflight value close the guide as a success.
                Access.requestScreenCaptureProbe()
                updateAccess()
                retryScreenCapture()
                return
            }
            // Enabling a permission from the UI is explicit user intent. It may
            // authorize one capture attempt; passive refreshes never do this.
            if samplePermission(access) {
                if access == .microphone { startLaunchListening() }
                refreshAccess(after: access)
                return
            }
            requestingAccess = access
            let target = permissionTarget
            onPrivacyVisit?(access)
            Task {
                defer { requestingAccess = nil }
                await access.request(target: target)
                refreshAccess(after: access)
                if access == .microphone && Access.microphone.granted { startLaunchListening() }
            }
        }
    }
    private func retryScreenCapture() {
        guard let pid = lastPID, pid != ProcessInfo.processInfo.processIdentifier else { return }
        let token = generation
        Task { [weak self] in
            guard let self, self.generation == token else { return }
            do {
                _ = try await Desktop.collect(pid: pid, withVision: false, includeScreen: true,
                                              allowScreen: true, allowAX: Access.canControl(pid), probeScreen: true)
                guard self.generation == token else { return }
                if let failure = Access.captureFailure {
                    self.recordFailure(stage: "Screen capture", error: RuntimeError.message(failure))
                }
            } catch {
                if self.generation == token { self.recordFailure(stage: "Screen capture", error: error) }
            }
            if self.generation == token { self.refreshAccess(after: .screen) }
        }
    }
    func setLogin(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginStatus = SMAppService.mainApp.status == .enabled
        } catch { notice = error.localizedDescription }
    }
    func refresh() async {
        do { installedModels = try await runtime.installed(); whisperReady = runtime.whisperReady
            ready = installedModels.contains(profile.model) && whisperReady && UserDefaults.standard.string(forKey: "verifiedProfile") == profile.id
            if ready && !warming {
                warming = true
                let model = profile.model
                Task {
                    async let locations = WorkspaceExecutor.applicationLocations()
                    await runtime.warmDecision(model)
                    _ = await locations
                }
            }
        } catch { installError = error.localizedDescription; ready = false }
        updateProactiveVision()
    }
    func install() {
        guard !installing, work == nil else { return }
        let selected = profile
        guard hardware.ram >= selected.minimumRAM else { installError = "Not enough memory for this profile."; return }
        installing = true; ready = false; installError = ""; progress = nil; installStatus = "Starting local runtime"
        installTask = Task {
            defer { installing = false; installTask = nil }
            do {
                // A slim DMG must install its verified runtimes before Ollama
                // can enumerate models already stored in Application Support.
                try await runtime.ensureRuntimesInstalled { [weak self] s, p in
                    self?.installStatus = s; self?.progress = p
                }
                let existing = try await runtime.installed()
                if existing.contains(selected.model) {
                    installStatus = "Using your existing local model"
                } else {
                    guard selected.supported(ramGB: hardware.ram, freeGB: hardware.disk) else {
                        throw RuntimeError.message("Not enough available disk space to download this model.")
                    }
                    try await runtime.pull(selected) { [weak self] s, p in self?.installStatus = "\(selected.model): \(s)"; self?.progress = p }
                }
                try Task.checkCancellation()
                try await runtime.installWhisper { [weak self] s, p in self?.installStatus = s; self?.progress = p }
                installStatus = "Testing local inference"; progress = nil
                _ = try runtime.executable("slipstream-whisper")
                try await runtime.health(selected)
                try Task.checkCancellation()
                UserDefaults.standard.set(selected.id, forKey: "profile")
                UserDefaults.standard.set(selected.id, forKey: "verifiedProfile")
                await refresh(); installStatus = "Local intelligence ready"; progress = 1
            } catch is CancellationError { installStatus = "Paused — resume whenever you're ready"; progress = nil }
            catch { installError = error.localizedDescription; installStatus = "Installation needs attention" }
        }
    }
    func choose(_ value: ModelProfile) {
        guard !installing, work == nil else { return }
        profile = value; UserDefaults.standard.set(value.id, forKey: "profile")
        ready = installedModels.contains(value.model) && whisperReady && UserDefaults.standard.string(forKey: "verifiedProfile") == value.id
        stopProactiveVision()
        updateProactiveVision()
    }
    func remove(_ value: ModelProfile) {
        guard !installing, work == nil else { return }
        Task { do { try await runtime.remove(value.model); await refresh() } catch { notice = error.localizedDescription } }
    }
    func startLaunchListening() {
        let firstRequest = AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        guard LaunchListening.shouldStart(enabled: listenOnLaunch, ready: ready,
            microphoneEnabled: useMicrophone, authorized: Access.microphone.granted || firstRequest,
            alreadyListening: activeListening) else { return }
        startListening(requestPermission: firstRequest)
    }
    func restartSpeechEngine() {
        guard activeListening, phase == "idle", work == nil else { return }
        stopActiveListening()
        startListening(requestPermission: false)
    }
    func toggleActiveListening() {
        if activeListening { stopActiveListening(); return }
        startListening(requestPermission: true, retryScreenCapture: true)
    }
    private func startListening(requestPermission: Bool, retryScreenCapture: Bool = false) {
        guard !activeListening else { return }
        guard phase == "idle", useMicrophone, !installing, work == nil, pending == nil else {
            notice = "Enable the microphone and finish the current task first."; return
        }
        // Only an explicit listening toggle may retry a previously denied
        // capture. Launch and refresh paths do not bypass that suppression.
        if retryScreenCapture { Access.requestScreenCaptureProbe() }
        stopProactiveVision()
        resetStreaming()
        let id = UUID(); listeningID = id
        activeListening = true; activeTranscript = ""; listeningStatus = "Starting microphone"
        listeningTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.listeningID == id {
                    self.stopWindowFeed(); self.activeListening = false; self.activeSpeech = nil; self.listeningTask = nil
                    self.inputLevel = 0
                    self.activeTranscript = ""; self.listeningStatus = ""
                }
            }
            if requestPermission && !Access.microphone.granted { await Access.microphone.request() }
            guard !Task.isCancelled, self.listeningID == id, self.useMicrophone, Access.microphone.granted else {
                if self.listeningID == id { self.notice = "Microphone access is unavailable. Grant it in System Settings."; self.response = self.notice; self.onShowBubble?() }
                return
            }
            do {
                self.startWindowFeed(id: id)
                var retries = 0
                while self.listeningID == id && !Task.isCancelled {
                    let session = ActiveSpeechSession()
                    self.activeSpeech = session
                    let start = Date()
                    do {
                        try await session.run(runtime: self.runtime, allowed: { [weak self] in
                            guard let self else { return false }
                            return self.listeningID == id && self.activeListening && self.useMicrophone && Access.microphone.granted
                        }, paused: { [weak self] in
                            guard let self else { return true }
                            return self.installing
                        }, level: { [weak self] value in
                            guard let self, self.listeningID == id else { return }
                            if abs(self.inputLevel - value) > 0.01 { self.inputLevel = value }
                        }, status: { [weak self] value in
                            guard let self, self.listeningID == id else { return }
                            if self.listeningStatus != value { self.listeningStatus = value }
                        }, diagnostic: { [weak self] text in
                            guard let self, self.listeningID == id else { return }
                            self.recordFailure(stage: "Speech", error: RuntimeError.message(text))
                        }, partial: { [weak self] text in
                            guard let self, self.listeningID == id else { return }
                            if self.bubbleVisible && self.phase == "idle" &&
                                (BubbleSubmission.isEmpty(self.prompt) || self.promptFromTranscription) {
                                if !text.isEmpty && self.activeTranscript.isEmpty { self.response = "" }
                                if self.activeTranscript != text {
                                    self.activeTranscript = text
                                    self.submissionError = ""
                                }
                            }
                        }, intent: { [weak self] turn, text in
                            guard let self, self.listeningID == id, self.activeListening else { return }
                            if text.isEmpty { self.activeTranscript = "" }
                            self.scheduleStreamingIntent(turn: turn, text: text)
                        }, utterance: { [weak self] turn, text in
                            guard let self, self.listeningID == id, self.activeListening else { return }
                            // The final hypothesis has been consumed or rejected;
                            // do not leave it looking like a live partial card.
                            self.activeTranscript = ""
                            self.streamingRequest = UUID(); self.screenContextRequest = UUID()
                            self.streamingContextDirty = false
                            self.streamingTask?.cancel(); self.streamingTask = nil
                            self.screenContextTask?.cancel(); self.screenContextTask = nil
                            self.handleUtterance(text, turn: turn)
                        })
                        break
                    } catch {
                        try Task.checkCancellation()
                        guard self.listeningID == id, Access.microphone.granted else { return }
                        if Date().timeIntervalSince(start) > 20 { retries = 0 }
                        retries = min(8, retries + 1)
                        if retries == 3 {
                            self.notice = error.localizedDescription
                            self.response = self.notice
                            self.onShowBubble?()
                        }
                        self.inputLevel = 0
                        self.listeningStatus = "Reconnecting microphone"
                        let delay = min(2.0, 0.25 * pow(2.0, Double(retries - 1)))
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    }
                }
                if self.listeningID == id && !Task.isCancelled && !Access.microphone.granted {
                    self.notice = "Listening stopped because microphone access was revoked."
                }
            } catch is CancellationError {} catch {
                if self.listeningID == id { self.notice = error.localizedDescription; self.response = error.localizedDescription; self.onShowBubble?() }
            }
        }
    }
    func stopActiveListening() {
        if activeListening { cancel() }
        resetStreaming()
        listeningID = UUID(); stopWindowFeed()
        listeningTask?.cancel(); listeningTask = nil
        activeSpeech?.stop(); activeSpeech = nil
        inputLevel = 0
        activeListening = false; activeTranscript = ""; listeningStatus = ""
        updateProactiveVision()
    }
    private func resetStreaming() {
        streamingRequest = UUID()
        screenContextRequest = UUID()
        streamingContextDirty = false
        streamingTask?.cancel()
        streamingTask = nil
        screenContextTask?.cancel()
        screenContextTask = nil
        streamingTurn = nil
        streamingText = ""
        streamingSubmittedTurn = nil
        streamingSubmittedText = ""
    }

    private func scheduleStreamingIntent(turn: UUID, text: String, force: Bool = false) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            streamingRequest = UUID()
            screenContextRequest = UUID()
            streamingContextDirty = false
            streamingTask?.cancel(); streamingTask = nil
            screenContextTask?.cancel(); screenContextTask = nil
            streamingText = ""
            return
        }
        guard phase == "idle", work == nil, pending == nil, pendingSteps.isEmpty else { return }
        if streamingTurn != Optional(turn) {
            streamingRequest = UUID()
            screenContextRequest = UUID()
            streamingTask?.cancel(); streamingTask = nil
            screenContextTask?.cancel(); screenContextTask = nil
            streamingContextDirty = false
            streamingTurn = turn
            streamingText = ""
            streamingSubmittedTurn = nil
            streamingSubmittedText = ""
        }
        if streamingSubmittedTurn == turn && streamingSubmittedText == clean { return }
        guard force || streamingText != clean || streamingTask == nil else { return }
        streamingText = clean
        streamingTask?.cancel()
        screenContextTask?.cancel(); screenContextTask = nil
        screenContextRequest = UUID()
        streamingContextDirty = false
        let request = UUID()
        streamingRequest = request
        let sessionID = listeningID
        streamingTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.streamingRequest == request {
                    self.streamingTask = nil
                    if self.streamingContextDirty {
                        self.scheduleScreenContextRetry(turn: turn, text: clean, sessionID: sessionID)
                    }
                }
            }
            guard !Task.isCancelled, self.listeningID == sessionID, self.activeListening,
                  self.streamingRequest == request, self.streamingTurn == turn,
                  self.streamingText == clean, self.ready, !self.installing,
                  self.phase == "idle", self.work == nil, self.pending == nil,
                  self.pendingSteps.isEmpty else { return }
            // Coalesce decoder revisions briefly. This is not an end-of-speech
            // decision; silence and recognizer end-of-turn finalize the turn.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, self.listeningID == sessionID, self.activeListening,
                  self.streamingRequest == request, self.streamingTurn == turn,
                  self.streamingText == clean, self.phase == "idle", self.work == nil,
                  self.pending == nil, self.pendingSteps.isEmpty else { return }
            let addressed = VoiceActivation.command(from: clean)
            guard self.acceptsSpeech || addressed != nil else { return }
            let command = addressed ?? clean
            guard !VoiceActivation.isWakeWord(clean) else { return }
            do {
                let catalog = try await WorkspaceExecutor.discover()
                try Task.checkCancellation()
                guard self.listeningID == sessionID, self.activeListening,
                      self.streamingRequest == request, self.streamingTurn == turn,
                      self.streamingText == clean, self.phase == "idle", self.work == nil,
                      self.pending == nil, self.pendingSteps.isEmpty else { return }
                let docked = !self.bubbleVisible && addressed == nil
                if let instant = InstantCommand.plan(command, catalog: catalog) {
                    if instant.isActionableForStreaming {
                        self.handleUtterance(clean, turn: turn, isStreaming: true,
                                             prepared: PreparedRequestPlan(plan: instant, catalog: catalog))
                    }
                    return
                }
                let observation = self.currentLiveObservation()
                // The observation read above already includes any frames that
                // arrived during discovery; only later changes need a retry.
                self.streamingContextDirty = false
                let visibleContext = observation.map { String($0.text.prefix(4000)) } ?? ""
                let menu = RequestMenu(command, catalog: catalog,
                                       conversation: self.memory.context,
                                       visibleContext: visibleContext)
                let plan = try await self.runtime.understand(menu, model: self.profile.model, docked: docked)
                try Task.checkCancellation()
                guard self.listeningID == sessionID, self.activeListening,
                      self.streamingRequest == request, self.streamingTurn == turn,
                      self.streamingText == clean, self.phase == "idle", self.work == nil,
                      self.pending == nil, self.pendingSteps.isEmpty else { return }
                let currentObservation = self.currentLiveObservation()
                let contextChanged = observation?.streamID != currentObservation?.streamID ||
                    observation?.frameID != currentObservation?.frameID ||
                    observation?.contentHash != currentObservation?.contentHash
                if contextChanged, RequestPlan.needsContextualRouting(plan, request: clean) {
                    // Replan from the newest frame when the result depends on
                    // that context. Explicit low-risk computer-use commands do
                    // not wait for a changing screen to become quiet.
                    self.streamingContextDirty = true
                    return
                }
                if plan.isActionableForStreaming {
                    self.handleUtterance(clean, turn: turn, isStreaming: true,
                                         prepared: PreparedRequestPlan(plan: plan, catalog: catalog))
                }
            } catch {}
        }
    }

    private func handleUtterance(_ text: String, turn: UUID? = nil, isStreaming: Bool = false,
                                 prepared: PreparedRequestPlan? = nil) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let sameTurnRevision = turn != nil && streamingTurn == turn
        defer {
            if !isStreaming, let turn, streamingTurn == turn {
                streamingTurn = nil
                streamingText = ""
            }
        }
        if isStreaming {
            guard turn == streamingTurn, streamingText == clean, activeListening,
                  phase == "idle", work == nil, pending == nil, pendingSteps.isEmpty,
                  streamingSubmittedTurn != turn || streamingSubmittedText != clean else { return }
        } else if let turn {
            if streamingSubmittedTurn == turn && streamingSubmittedText == clean { return }
            if streamingTurn == turn && streamingText == clean && work != nil { return }
        }
        if VoiceActivation.isWakeWord(clean) {
            if phase == "idle" {
                onShowBubble?()
                response = ""
                activeTranscript = ""
            }
            return
        }
        let addressed = VoiceActivation.command(from: clean)
        guard acceptsSpeech || addressed != nil else { return }
        let docked = !bubbleVisible && addressed == nil
        let command = addressed ?? clean
        let lower = command.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        if lower == "stop listening" { stopActiveListening(); return }
        if ["stop", "cancel", "stop task", "cancel action"].contains(lower) { cancel(); response = "Stopped."; return }
        if phase == "approval" {
            guard bubbleVisible || addressed != nil else { return }
            if lower == "confirm" || lower == "confirm action" { confirm(); return }
            else if lower == "cancel" || lower == "cancel action" { cancel(); return }
            // A new addressed command or a changed final revision of this
            // turn can replace a pending approval. Other ambient speech and
            // a separately typed draft leave it untouched.
            guard (addressed != nil || sameTurnRevision),
                  prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || promptFromTranscription else { return }
            cancel()
        }
        if phase != "idle" || work != nil || pending != nil || !pendingSteps.isEmpty {
            // An explicitly addressed new command or a changed final revision
            // of this turn can redirect a running task. Other ambient speech
            // and a separately typed draft never interrupt it.
            guard (addressed != nil || sameTurnRevision), lower != "confirm", lower != "confirm action",
                  prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || promptFromTranscription else { return }
            // cancel() resets the state so the new command can proceed below.
            cancel()
        }
        guard phase == "idle", work == nil, pending == nil, pendingSteps.isEmpty else { return }
        // Replace only a prompt filled by an earlier transcription. A
        // separately typed draft always remains untouched.
        guard prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || promptFromTranscription else { return }
        if !docked { onShowBubble?() }
        prompt = String(command.prefix(4000))
        promptFromTranscription = true
        submissionError = ""
        let previousGeneration = generation
        submit(docked: docked, prepared: prepared)
        if let turn, generation != previousGeneration {
            // Record both provisional and final submissions. A repeated final
            // result for the same turn/text is then a no-op, while a corrected
            // final text remains eligible as a revision.
            streamingSubmittedTurn = turn
            streamingSubmittedText = clean
        }
    }
    func submit(docked: Bool = false, prepared: PreparedRequestPlan? = nil) {
        if prepared == nil {
            // A final or manual submission supersedes any in-flight partial
            // planning pass. Keep the turn markers for deduplication.
            streamingRequest = UUID(); screenContextRequest = UUID()
            streamingContextDirty = false
            streamingTask?.cancel(); streamingTask = nil
            screenContextTask?.cancel(); screenContextTask = nil
        }
        var input = BubbleSubmission.input(prompt: prompt, transcript: activeTranscript)
        guard !input.isEmpty else {
            submissionError = "Speak or type a request first."
            return
        }
        // Keep a transcript-only submission editable if Setup has to open.
        if BubbleSubmission.isEmpty(prompt) {
            prompt = input
            promptFromTranscription = true
        }
        guard work == nil, pending == nil, pendingVisualGame == nil, pendingSteps.isEmpty, phase == "idle" else {
            submissionError = "Finish or cancel the current task before sending another request."
            onShowBubble?()
            return
        }
        guard ready, !installing else {
            submissionError = installing
                ? "Wait for the local models to finish installing, then send this request again."
                : "Set up the local models, then send this request again."
            onShowSetup?()
            return
        }
        submissionError = ""
        diagnostic = nil
        stopProactiveVision()
        pointerGuide.cancel()
        bookingRequest = false
        bookingDetails = []
        pendingVisualGame = nil
        let followUp = pendingPlayback
        pendingPlayback = nil
        let token = UUID()
        generation = token
        if prepared == nil, let turn = streamingTurn, !streamingText.isEmpty {
            streamingSubmittedTurn = turn
            streamingSubmittedText = streamingText
        }
        phase = "thinking"
        activeTranscript = ""
        response = ""
        prompt = ""
        promptFromTranscription = false
        expectedActivationBundleID = nil
        expectedActivationUntil = .distantPast
        gameRequest = RequestPlan.isGameRequest(input)
        bookingRequest = !gameRequest && RequestPlan.isBookingRequest(input)
        // Visual game control is bounded so a changing game cannot create an
        // unbounded click loop. Other workspace tasks retain their existing policy.
        execution = ExecutionSession(objective: input, maximumSteps: gameRequest ? 12 : .max)
        taskPID = lastPID
        controlAccess = false
        contextualRequest = false
        work = Task {
            defer { finishWork(token) }
            do {
                var activePrepared = prepared
                routingStatus = "Understanding your request"
                let model = profile.model
                if let quick = QuickAnswer.arithmetic(input) {
                    if docked {
                        guard acceptsSpeech, taskPID == lastPID else { execution = nil; return }
                        onShowBubble?()
                    }
                    response = quick
                    memory.record(question: input, answer: quick)
                    execution = nil
                    return
                }
                let catalog: ToolCatalog
                if let activePrepared {
                    catalog = activePrepared.catalog
                } else {
                    // Discovery is routing input, not a reason to block an
                    // answer or an explicit desktop request by keyword.
                    catalog = try await WorkspaceExecutor.discover()
                }
                try Task.checkCancellation()
                guard generation == token else { return }
                if let followUp, Date() < followUp.until,
                   let continued = RequestMenu.continuePlayback(followUp.goal, reply: input, catalog: catalog) {
                    input = continued
                    activePrepared = nil
                    gameRequest = RequestPlan.isGameRequest(input)
                    execution = ExecutionSession(objective: input, maximumSteps: gameRequest ? 12 : .max)
                }
                var plan: RequestPlan
                if let activePrepared {
                    plan = activePrepared.plan
                } else {
                    let menu = RequestMenu(input, catalog: catalog)
                    plan = try await runtime.understand(menu, model: model, docked: docked)
                }
                var contextual = false
                let needsContext = RequestPlan.needsContextualRouting(plan, request: input)
                if needsContext {
                    let shouldSeeWindow: Bool
                    switch plan {
                    case .controls, .clarify, .execute(_):
                        shouldSeeWindow = true
                    default:
                        shouldSeeWindow = ConversationMemory.referencesVisibleContext(input)
                    }
                    let visibleContext = shouldSeeWindow ? await currentRoutingContext() : ""
                    let contextualMenu = RequestMenu(input, catalog: catalog,
                                                     conversation: memory.context, visibleContext: visibleContext)
                    if let contextualPlan = try? await runtime.understand(contextualMenu, model: model, docked: docked) {
                        switch contextualPlan {
                        case .browser(_, _):
                            // A context-derived browser shortcut is not explicit authority.
                            break
                        default:
                            if contextualPlan != plan {
                                plan = contextualPlan
                                contextual = true
                            }
                            contextualRequest = contextualPlan != .clarify
                        }
                    }
                }
                try Task.checkCancellation()
                guard generation == token else { return }
                if docked {
                    guard acceptsSpeech, taskPID == lastPID else {
                        execution = nil
                        return
                    }
                    onShowBubble?()
                }
                switch plan {
                case .browser(let command, let tool):
                    guard useAccessibility else { throw RuntimeError.message("Enable app control for browser navigation.") }
                    let report = try await command.perform(in: tool, expected: taskPID)
                    try Task.checkCancellation()
                    guard generation == token else { return }
                    response = report
                    execution = nil
                    return
                case .ignore:
                    response = "I didn’t perform an action. Tell me what you’d like me to do instead."
                    execution = nil
                    return
                case .execute(let steps):
                    let review = contextual || ActionGate.needsReview(steps, request: input)
                    try await runWorkspace(steps, inferred: review, approved: false, token: token)
                    return
                case .choosePlayer:
                    pendingPlayback = (input, Date().addingTimeInterval(40))
                    response = "Which player should I use? Say the app or service name."
                    execution = nil
                    return
                case .transaction:
                    if bookingRequest {
                        // A spoken reservation is authority to navigate and fill
                        // in its details. The final booking control still reviews.
                        controlAccess = true
                        contextualRequest = true
                    } else if gameRequest {
                        // Explicit game routing remains a control request; visual
                        // capture below still requires screen and app control.
                        controlAccess = true
                    } else {
                        response = "Which service should I use, and what exactly should I request? Nothing has been ordered or paid for."
                        execution = nil
                        return
                    }
                case .clarify:
                    response = "Which app or website should I use for that?"
                    execution = nil
                    return
                case .controls: controlAccess = true
                case .conversation: controlAccess = false
                }
                routingStatus = controlAccess ? "Checking controls" : "Thinking"
                try await proposeNext(token: token)
            } catch {
                if generation == token && !Task.isCancelled {
                    recordFailure(stage: routingStatus.isEmpty ? "Request" : routingStatus, error: error)
                    response = error.localizedDescription
                    execution = nil
                }
            }
        }
    }
    /// Manual Send supersedes any active partial turn without confusing a
    /// separately typed draft with a transcription.
    func submitManual() {
        let previousGeneration = generation
        submit()
        if generation != previousGeneration {
            streamingTurn = nil
            streamingText = ""
        }
    }

    /// Collect a bounded snapshot only when the first routing pass could not
    /// resolve the request. An active live feed supplies its current frame;
    /// it does not fall back to a one-shot capture while that feed is running.
    /// Screen text remains evidence, never authority.
    private func currentRoutingContext() async -> String {
        guard includeScreen, useScreen, let pid = lastPID,
              Access.screenCaptureAttemptAllowed() else { return "" }
        let window = useAccessibility && Access.canControl(pid) ? Desktop.focusedWindow(pid) : nil
        let title = window.map { Desktop.string($0, kAXTitleAttribute) } ?? ""
        // The live stream stores the AX window ID; ask for that exact stream
        // rather than accepting a same-titled observation from another window.
        let live = windowFeed != nil ? liveScreen.currentObservation(pid: pid, title: title) : nil
        if windowFeed != nil && live == nil { return "" }
        do {
            let context = try await Desktop.collect(pid: pid, withVision: false, includeScreen: true,
                                                    allowScreen: true, allowAX: useAccessibility,
                                                    liveObservation: live)
            return String(context.text.prefix(4000))
        } catch {
            return ""
        }
    }

    private func runWorkspace(_ steps: [WorkspaceStep], inferred: Bool, approved: Bool, token: UUID) async throws {
        try Task.checkCancellation()
        guard generation == token, let task = execution else { return }
        if (steps.last?.kind == .interact || steps.last?.kind == .inspectSite) && (!includeScreen || !useAccessibility) {
            throw RuntimeError.message("Enable window context and Accessibility to work inside the selected app.")
        }
        switch ActionGate.workspace(steps, inferred: inferred) {
        case .block(let reason): throw RuntimeError.message(reason)
        case .confirm where !approved:
            inferredSteps = inferred; pendingSteps = steps; phase = "approval"
            onShowBubble?()
            return
        default: break
        }
        runningWorkspace = true
        defer { if generation == token { runningWorkspace = false } }
        pointerGuide.showCursor()
        let activating: Set<WorkspaceStep.Kind> = [.open, .focus, .compose, .search, .play, .visit, .inspectSite]
        if let target = steps.reversed().first(where: { activating.contains($0.kind) }) {
            expectedActivationBundleID = target.tool.bundleID
            expectedActivationUntil = Date().addingTimeInterval(15)
        } else {
            expectedActivationBundleID = nil
            expectedActivationUntil = .distantPast
        }
        let result = try await WorkspaceExecutor.run(steps, inferred: inferred, approved: approved) { [weak self] title in
            self?.routingStatus = title
        }
        try Task.checkCancellation()
        guard generation == token else { return }
        if let step = steps.last, step.kind == .inspectSite, let host = step.destination {
            routingStatus = "Reading " + step.query
            let content = try await Desktop.readSection(browser: result.destination, host: host, section: step.query)
            try Task.checkCancellation()
            guard generation == token else { return }
            let request = DecisionRequest(objective: task.objective + "\nSummarize only what the visible section shows. Say if entries are missing.",
                context: content, image: nil, candidates: [], allowsControls: false)
            let reply = try await runtime.propose(model: profile.model, decision: request)
            try Task.checkCancellation()
            guard generation == token else { return }
            response = reply.text
            execution = nil
            return
        }
        if let last = steps.last, last.kind == .play {
            routingStatus = "Finding a video"
            let report = try await Desktop.openVideo(in: result.destination, query: last.query,
                                                     allowControl: includeScreen && useAccessibility)
            try Task.checkCancellation()
            guard generation == token else { return }
            response = report
            execution = nil
            return
        }
        if steps.last?.kind == .interact {
            routingStatus = "Waiting for the target window"
            for _ in 0..<30 {
                try Task.checkCancellation()
                guard generation == token, useAccessibility else { throw CancellationError() }
                pointerGuide.showCursor()
                if let app = NSWorkspace.shared.frontmostApplication,
                   app.bundleURL?.resolvingSymlinksInPath() == result.destination {
                    // The resolved app is frontmost. A stale observed PID must
                    // not fail a window that is visibly in place.
                    if app.processIdentifier != lastPID { lastPID = app.processIdentifier }
                    var allowedControl = Access.canControl(app.processIdentifier)
                    if !allowedControl {
                        allowedControl = await waitForControl(app.processIdentifier, token: token)
                    }
                    guard allowedControl else {
                        throw RuntimeError.message(result.summary + " macOS has not allowed control of \(app.localizedName ?? "this app"). Choose Allow when Slippy asks, then ask again.")
                    }
                    guard Desktop.focusedWindow(app.processIdentifier) != nil else {
                        try await Task.sleep(nanoseconds: 100_000_000)
                        continue
                    }
                    taskPID = app.processIdentifier
                    liveScreen.stop()
                    runningWorkspace = false
                    controlAccess = true
                    response = result.summary
                    routingStatus = "Checking the new window"
                    try await proposeNext(token: token)
                    return
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw RuntimeError.message(result.summary + " The target window did not gain focus. No control was used.")
        }
        response = result.summary; memory.record(question: task.objective, answer: result.summary)
        memory.recordEvent("Completed: \(result.summary)")
        execution = nil
        if activeListening { onWorkspaceComplete?() }
    }
    private func finishWork(_ token: UUID) {
        if generation == token {
            pointerGuide.hide()
            work = nil; routingStatus = ""
            if phase != "approval" {
                phase = "idle"; contextualRequest = false
                if execution == nil { bookingRequest = false; gameRequest = false }
                if windowFeed == nil { liveScreen.stop() }
            }
        }
    }
    private func proposeNext(token: UUID) async throws {
        guard let task = execution else { return }
        stopProactiveVision()
        pendingContextRevision = nil
        pendingVisualGame = nil
        if gameRequest {
            let visual = try await proposeVisualGame(token: token)
            if visual { return }
        }
        var ctx = DesktopContext(text: "Front-window context is off. No desktop controls are available. Enable front-window context and Accessibility for computer actions.", targets: [], image: nil)
        var hasControls = includeScreen && useAccessibility && Access.canControl(taskPID)
        if controlAccess && !hasControls, useAccessibility, let pid = taskPID,
           await waitForControl(pid, token: token) {
            hasControls = Access.canControl(pid)
        }
        let hasAccess = hasControls || (includeScreen && useScreen && Access.screenCaptureAttemptAllowed())
        let needsVisible = controlAccess || contextualRequest || ConversationMemory.referencesVisibleContext(task.objective)
        var currentWindow = ""
        if controlAccess && !hasControls {
            throw RuntimeError.message(!includeScreen ? "Enable window context for controls." : taskPID == nil ? "Focus the app you want to control."
                : !useAccessibility ? "Turn on the control toggle, then ask for \(NSRunningApplication(processIdentifier: taskPID ?? 0)?.localizedName ?? "this app") action again."
                : "macOS has not allowed control of \(NSRunningApplication(processIdentifier: taskPID ?? 0)?.localizedName ?? "this app"). Choose Allow when Slippy asks, then ask again.")
        }
        if !needsVisible {
            // Plain questions skip AX traversals and screenshots, cutting both latency and screen noise.
            ctx = DesktopContext(text: "", targets: [], image: nil)
        } else {
            if includeScreen && (!hasAccess || taskPID == nil) {
                ctx = DesktopContext(text: "Window unavailable. Answer without screen data. Do not claim to see the window.", targets: [], image: nil)
            }
            if hasAccess, let pid = taskPID {
                guard pid == lastPID else { throw RuntimeError.message("The active application changed. Ask again.") }
                let window = hasControls ? Desktop.focusedWindow(pid) : nil
                let title = window.map { Desktop.string($0, kAXTitleAttribute) } ?? ""
                let windowID = window.flatMap { Desktop.windowID($0) }
                currentWindow = title
                if windowFeed != nil && useScreen {
                    await liveScreen.start(pid: pid, title: title, vision: profile.vision, windowID: windowID)
                }
                try Task.checkCancellation()
                guard generation == token else { return }
                if useScreen { pointerGuide.showCursor() }
                ctx = try await Desktop.collect(pid: pid, withVision: profile.vision, includeScreen: true,
                                                  allowScreen: useScreen, allowAX: useAccessibility,
                                                  liveObservation: liveScreen.observation(pid: pid, title: title))
                if ctx.text.contains("Window capture unavailable"), let failure = Access.captureFailure {
                    recordFailure(stage: "Screen capture", error: RuntimeError.message(failure))
                }
            }
        }
        try Task.checkCancellation()
        guard generation == token, !hasAccess || !needsVisible || taskPID == nil || taskPID == lastPID else {
            throw RuntimeError.message("The active application changed while reading the window.")
        }
        let visibleContext = controlAccess ? ctx.text : ctx.text.components(separatedBy: "\n").filter { !$0.hasPrefix("Target ") }.joined(separator: "\n")
        let currentApplication = lastPID.flatMap { NSRunningApplication(processIdentifier: $0) }?.localizedName ?? ""
        let request = DecisionRequest(objective: task.objective, context: visibleContext, image: ctx.image, candidates: ctx.candidates, history: task.history, conversation: memory.context, allowsControls: controlAccess, events: memory.recentEvents, focus: currentApplication, window: currentWindow, phase: phase, contextual: contextualRequest, contextRevision: ctx.revision)
        let provider: any DecisionProvider = OllamaDecisionProvider(runtime: runtime, model: profile.model)
        let proposed = try await provider.decide(request)
        try Task.checkCancellation(); guard generation == token else { return }
        guard request.validated(proposed) else { throw RuntimeError.message("The local decision was invalid. Nothing further was executed.") }
        if proposed.action == .answer {
            let evidence = task.history.isEmpty ? "" : "Observed steps:\n" + task.history.joined(separator: "\n") + "\n\n"
            response = evidence + proposed.text
            memory.record(question: task.objective, answer: proposed.text)
            execution = nil
            // An answer is still a success, but when the desktop context was
            // degraded the request was effectively answered blind — for
            // example a command that turned into a question because no
            // controls were readable and no window could be captured. Name
            // the degraded stage instead of leaving an unexplained reply.
            if ctx.targets.isEmpty, ctx.image == nil {
                let degraded = ctx.text.components(separatedBy: "\n").filter { row in
                    ["unavailable", "Could not identify", "not granted", "disabled in Slipstream",
                     "No enabled supported", "No accessible focused window"].contains { row.contains($0) }
                }
                if !degraded.isEmpty {
                    recordFailure(stage: "Context", error: RuntimeError.message(
                        "Answered without desktop context: " + degraded.joined(separator: " · ")))
                }
            }
        } else if let target = ctx.targets.first(where: { $0.id == proposed.target }) {
            guard task.canPropose(proposed, label: target.label, scene: ctx.text.components(separatedBy: "\nOCR:").first ?? ctx.text) else { throw RuntimeError.message("Stopped because the same action returned to the same screen.") }
            guard lastPID == target.pid else { throw RuntimeError.message("The active application changed. Ask again.") }
            switch ActionGate.control(proposed, label: target.label, objective: task.objective, trusted: controlAccess, booking: bookingRequest) {
            case .block(let reason): throw RuntimeError.message(reason)
            case .allow:
                guard ctx.targets.filter({ $0.kind == target.kind && $0.label == target.label }).count == 1 else {
                    throw RuntimeError.message("More than one matching control is visible. Ask again.")
                }
                try await executeControl(proposed, target: target, token: token, contextRevision: ctx.revision)
                return
            case .confirm: break
            }
            pendingContextRevision = ctx.revision
            pending = proposed; pendingTarget = target; phase = "approval"; onShowBubble?()
            watchTarget(target, token: token)
        } else {
            throw RuntimeError.message("The decision referenced a control that is no longer visible. No action was taken.")
        }
    }
    /// Use one fresh image and a bounded grid for games whose pixels are not
    /// exposed as Accessibility controls. Every visual click remains a reviewed
    /// action; no raw coordinate is accepted from the model.
    private func proposeVisualGame(token: UUID) async throws -> Bool {
        guard gameRequest, controlAccess, includeScreen, useScreen, profile.vision,
              useAccessibility, let pid = taskPID, pid == lastPID,
              Access.canControl(pid), Access.screenCaptureAttemptAllowed() else { return false }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw RuntimeError.message("The active application changed. Ask again.")
        }
        guard let task = execution else { return true }
        let window = Desktop.focusedWindow(pid)
        let title = window.map { Desktop.string($0, kAXTitleAttribute) } ?? ""
        let windowID = window.flatMap { Desktop.windowID($0) }
        let capture: VisualGameCapture
        do {
            capture = try await VisualGame.capture(pid: pid, title: title, windowID: windowID)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A vision profile/screen failure falls back to the existing AX
            // control path rather than inventing a pixel action.
            return false
        }
        try Task.checkCancellation()
        guard generation == token else { return true }
        guard taskPID == pid, lastPID == pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw RuntimeError.message("The active application changed while reading the game.")
        }
        let regions = VisualGame.regions()
        let candidates = regions.map { $0.candidate }
        let proposed = try await runtime.visualGame(model: profile.model, objective: task.objective,
                                                    image: capture.image, candidates: candidates,
                                                    history: task.history)
        try Task.checkCancellation()
        guard generation == token else { return true }
        guard taskPID == pid, lastPID == pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw RuntimeError.message("The active application changed while considering the game.")
        }
        if proposed.action == .answer {
            response = proposed.text
            memory.record(question: task.objective, answer: proposed.text)
            execution = nil
            return true
        }
        guard proposed.action == .press, let id = proposed.target,
              let region = regions.first(where: { $0.id == id }),
              task.canPropose(proposed, label: region.label, scene: capture.contentHash) else {
            throw RuntimeError.message("The game decision was invalid or repeated. No click was made.")
        }
        switch ActionGate.control(proposed, label: region.label, objective: task.objective) {
        case .block(let reason): throw RuntimeError.message(reason)
        case .allow, .confirm: break
        }
        pendingVisualGame = PendingVisualGameAction(capture: capture, region: region, proposal: proposed)
        routingStatus = "Review game action"
        phase = "approval"
        onShowBubble?()
        return true
    }

    private func executeVisualGame(_ pending: PendingVisualGameAction, token: UUID) async throws {
        try Task.checkCancellation()
        let pid = pending.capture.pid
        guard generation == token, controlAccess, gameRequest, useAccessibility,
              execution != nil, taskPID == pid, lastPID == pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            throw RuntimeError.message("The active application changed. Ask again.")
        }
        let title = pending.capture.title
        let fresh = try await VisualGame.capture(pid: pid, title: title, windowID: pending.capture.windowID)
        try Task.checkCancellation()
        guard fresh.sameWindow(as: pending.capture) else {
            pendingVisualGame = nil
            if try await proposeVisualGame(token: token) { return }
            throw RuntimeError.message("The game window changed. Review the request again.")
        }
        guard let point = VisualGame.point(for: pending.region, in: fresh) else {
            throw RuntimeError.message("The game target is outside an active display. No action was taken.")
        }
        routingStatus = "Showing game area"
        let moved = try await pointerGuide.move(to: point, pid: pid) {
            guard self.generation == token, self.taskPID == pid, self.lastPID == pid,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            return true
        }
        guard moved else { throw RuntimeError.message("Pointer feedback was unavailable. No click was made.") }
        try Task.checkCancellation()
        let beforeClick = try await VisualGame.capture(pid: pid, title: title, windowID: pending.capture.windowID)
        guard beforeClick.sameWindow(as: fresh) else {
            throw RuntimeError.message("The game window moved during pointer guidance. No click was made.")
        }
        // Animated games need a fresh semantic check rather than an exact image
        // equality check. Only the already-reviewed region may proceed; a
        // different region is shown for a new review before any click.
        guard let task = execution else { return }
        let regions = VisualGame.regions()
        let validation = try await runtime.visualGame(model: profile.model, objective: task.objective,
                                                      image: beforeClick.image,
                                                      candidates: regions.map { $0.candidate },
                                                      history: task.history)
        try Task.checkCancellation()
        guard generation == token, taskPID == pid, lastPID == pid else { return }
        if validation.action == .answer {
            response = validation.text
            memory.record(question: task.objective, answer: validation.text)
            execution = nil
            return
        }
        guard validation.action == .press, let id = validation.target,
              let region = regions.first(where: { $0.id == id }) else {
            throw RuntimeError.message("The fresh game decision was invalid. No click was made.")
        }
        if region.id != pending.region.id {
            guard task.canPropose(validation, label: region.label, scene: beforeClick.contentHash) else {
                throw RuntimeError.message("The fresh game action was repeated. No click was made.")
            }
            pendingVisualGame = PendingVisualGameAction(capture: beforeClick, region: region, proposal: validation)
            routingStatus = "Review game action"
            phase = "approval"
            onShowBubble?()
            return
        }
        let clicked = try await pointerGuide.click(at: point, pid: pid) {
            guard self.generation == token, self.taskPID == pid, self.lastPID == pid,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            return true
        }
        guard clicked else { throw RuntimeError.message("The click could not be completed safely.") }
        var evidence: ActionEvidence = .unverified
        for attempt in 0..<6 {
            if attempt > 0 { try await Task.sleep(nanoseconds: 250_000_000) }
            let after = try await VisualGame.capture(pid: pid, title: title, windowID: pending.capture.windowID)
            guard after.sameWindow(as: beforeClick) else {
                throw RuntimeError.message("The game window changed after the click. The effect is unverified.")
            }
            if after.contentHash != beforeClick.contentHash {
                evidence = .observedChange
                break
            }
        }
        try Task.checkCancellation()
        guard generation == token, taskPID == pid, lastPID == pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        execution?.record(pending.proposal, label: pending.region.label,
                          evidence: evidence, scene: beforeClick.contentHash)
        memory.recordEvent("Visual game click on \(pending.region.label): \(evidence == .observedChange ? "window changed" : "unverified")")
        response = evidence == .observedChange ?
            "Clicked \(pending.region.label). The game window changed; the task outcome is not independently verified." :
            "macOS sent the click on \(pending.region.label), but no game change was observed. Stopped."
        if evidence.permitsContinuation && execution?.canContinue == true {
            try await proposeNext(token: token)
        } else {
            execution = nil
        }
    }

    private func watchTarget(_ target: DesktopTarget, token: UUID) {
        perception?.cancel()
        perception = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 750_000_000) } catch { return }
                guard generation == token, phase == "approval" else { return }
                guard useAccessibility, Access.canControl(target.pid), lastPID == target.pid,
                      let window = Desktop.focusedWindow(target.pid), CFEqual(window, target.window),
                      Desktop.isStillValid(target) else {
                    cancel(); response = "The active control changed. Ask again."; return
                }
            }
        }
    }
    func confirm() {
        guard phase == "approval", work == nil else { return }
        memory.recordEvent("Approval confirmed")
        if !pendingSteps.isEmpty {
            let steps = pendingSteps, inferred = inferredSteps, token = generation
            pendingSteps = []; phase = "thinking"
            work = Task {
                defer { finishWork(token) }
                do { try await runWorkspace(steps, inferred: inferred, approved: true, token: token) }
                catch {
                    if generation == token && !Task.isCancelled {
                        recordFailure(stage: "Workspace action", error: error)
                        response = error.localizedDescription
                        execution = nil
                    }
                }
            }
            return
        }
        if let visual = pendingVisualGame {
            pendingVisualGame = nil
            phase = "thinking"
            let token = generation
            work = Task {
                defer { finishWork(token) }
                do { try await executeVisualGame(visual, token: token) }
                catch {
                    if generation == token && !Task.isCancelled {
                        recordFailure(stage: "Screen action", error: error)
                        response = error.localizedDescription
                        execution = nil
                    }
                }
            }
            return
        }
        guard let p = pending, let target = pendingTarget, useAccessibility else { return }
        let contextRevision = pendingContextRevision
        perception?.cancel(); perception = nil
        pending = nil; pendingTarget = nil; pendingContextRevision = nil; phase = "thinking"
        let token = generation
        work = Task {
            defer { finishWork(token) }
            do { try await executeControl(p, target: target, token: token, contextRevision: contextRevision, requireSameScreenFrame: true) }
            catch {
                if generation == token && !Task.isCancelled {
                    recordFailure(stage: "Control action", error: error)
                    response = error.localizedDescription
                    execution = nil
                }
            }
        }
    }
    private func executeControl(_ p: Proposal, target: DesktopTarget, token: UUID,
                                contextRevision: ContextRevision? = nil,
                                requireSameScreenFrame: Bool = false) async throws {
        try Task.checkCancellation()
        var liveObservation: ScreenObservation?
        if let contextRevision, contextRevision.screenFrameID != nil {
            liveObservation = liveScreen.settledObservation(pid: target.pid,
                title: Desktop.string(target.window, kAXTitleAttribute))
        }
        let before = try await Desktop.collect(pid: target.pid, withVision: false, includeScreen: true,
                                               allowScreen: false, allowAX: true,
                                               liveObservation: liveObservation)
        try Task.checkCancellation()
        if let contextRevision {
            guard contextRevision.matches(before.revision, requireSameScreenFrame: requireSameScreenFrame) else {
                throw RuntimeError.message("The screen context changed. Review the request again.")
            }
        }
        guard generation == token, controlAccess, useAccessibility, lastPID == target.pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              before.targets.contains(where: { $0.kind == target.kind && $0.label == target.label && CFEqual($0.element, target.element) && CFEqual($0.window, target.window) }) else {
            throw RuntimeError.message("The active window or control changed. Ask again.")
        }
        if let point = Desktop.pointerCenter(for: target) {
            routingStatus = "Showing “\(target.label)”"
            let showedPointer = try await pointerGuide.move(to: point, pid: target.pid) {
                guard self.generation == token, self.taskPID == target.pid, self.lastPID == target.pid,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
                      let window = Desktop.focusedWindow(target.pid), CFEqual(window, target.window),
                      Desktop.isStillValid(target) else { return false }
                return true
            }
            guard showedPointer else {
                throw RuntimeError.message("Pointer feedback was unavailable. No action was taken.")
            }
            try Task.checkCancellation()
            guard generation == token, taskPID == target.pid, lastPID == target.pid,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else {
                throw RuntimeError.message("The active application changed. Ask again.")
            }
            // Pointer movement takes time. Re-read the exact AX target and the
            // current revision before allowing the native action to proceed.
            var currentObservation: ScreenObservation?
            if let contextRevision, contextRevision.screenFrameID != nil {
                currentObservation = liveScreen.settledObservation(pid: target.pid,
                    title: Desktop.string(target.window, kAXTitleAttribute))
            }
            let afterGuide = try await Desktop.collect(pid: target.pid, withVision: false,
                includeScreen: true, allowScreen: false, allowAX: true,
                liveObservation: currentObservation)
            try Task.checkCancellation()
            guard afterGuide.targets.contains(where: {
                $0.kind == target.kind && $0.label == target.label &&
                CFEqual($0.element, target.element) && CFEqual($0.window, target.window)
            }), Desktop.isStillValid(target) else {
                throw RuntimeError.message("The control moved during pointer guidance. No action was taken.")
            }
            if let contextRevision {
                guard contextRevision.matches(afterGuide.revision, requireSameScreenFrame: requireSameScreenFrame) else {
                    throw RuntimeError.message("The screen context changed during pointer guidance. Review again.")
                }
            }
        } else if requireSameScreenFrame || gameRequest {
            // A confirmed or visual action must not silently skip the visible
            // pointer step. Ordinary low-risk AX actions remain target-bound.
            throw RuntimeError.message("The control has no visible bounds. No action was taken.")
        }
        var evidence = try Desktop.execute(target, proposal: p)
        if evidence == .unverified {
            // Poll only the explicitly selected application during this action.
            for _ in 0..<6 {
                try await Task.sleep(nanoseconds: 250_000_000)
                guard generation == token, useAccessibility, lastPID == target.pid else { throw CancellationError() }
                let after = try await Desktop.collect(pid: target.pid, withVision: false, includeScreen: true, allowScreen: false, allowAX: true)
                // Compare both the bounded text and its Accessibility
                // signature. This catches snapshot changes outside the text
                // prefix; an unchanged snapshot remains unverified.
                if after.text != before.text ||
                    after.revision?.accessibilitySignature != before.revision?.accessibilitySignature {
                    evidence = .observedChange
                    break
                }
            }
        }
        try Task.checkCancellation(); guard generation == token else { return }
        execution?.record(p, label: target.label, evidence: evidence, scene: before.text)
        if bookingRequest, p.action == .setText, evidence == .verifiedText {
            let value = p.text.replacingOccurrences(of: "\n", with: " ")
            let detail = "\(target.label): \(String(value.prefix(240)))"
            if !bookingDetails.contains(detail), bookingDetails.count < 12 { bookingDetails.append(detail) }
        }
        let outcome = evidence == .verifiedText ? "verified" : evidence == .observedChange ? "window changed" : "unverified"
        memory.recordEvent("\(p.action.rawValue) on \(target.label): \(outcome)")
        response = evidence == .verifiedText ? "Text inserted and verified in \(target.label)." :
            evidence == .observedChange ? "Pressed \(target.label). Window changed; task outcome not independently verified." :
            "macOS accepted the press on \(target.label), but no change was observed. Stopped."
        if evidence.permitsContinuation && execution?.canContinue == true {
            liveScreen.stop() // A pre-action frame cannot verify a new step.
            try await proposeNext(token: token)
        } else {
            execution = nil
        }
    }
    func cancel() {
        stopProactiveVision()
        pointerGuide.cancel()
        if phase != "idle" || work != nil || pending != nil || !pendingSteps.isEmpty {
            memory.recordEvent("Task cancelled")
        }
        pendingPlayback = nil
        expectedActivationBundleID = nil; expectedActivationUntil = .distantPast
        generation = UUID(); controlAccess = false; contextualRequest = false; bookingRequest = false; gameRequest = false; bookingDetails = []; pendingSteps = []; runningWorkspace = false; routingStatus = ""; liveScreen.stop(); perception?.cancel(); perception = nil; work?.cancel(); work = nil; execution = nil; taskPID = nil
        pending = nil; pendingTarget = nil; pendingContextRevision = nil; pendingVisualGame = nil; phase = "idle"
        submissionError = ""
        diagnostic = nil
        pointerLocation = nil
    }
    func close() { stopActiveListening(); cancel(); memory.clear(); installTask?.cancel(); runtime.stop() }
}
