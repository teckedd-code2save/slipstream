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
    @Published var prompt = ""
    @Published var response = ""
    @Published var includeScreen: Bool {
        didSet {
            guard oldValue != includeScreen else { return }
            UserDefaults.standard.set(includeScreen, forKey: "windowContext")
            if !includeScreen {
                stopWindowFeed()
                if phase != "idle" { cancel() }
            } else if activeListening { startWindowFeed(id: listeningID) }
        }
    }
    @Published var pending: Proposal?
    @Published var pendingTarget: DesktopTarget?
    @Published var lastPID: pid_t? {
        didSet {
            if oldValue != lastPID {
                streamingWindow = false; liveScreen.stop()
            }
        }
    }
    @Published var appearance: String { didSet { UserDefaults.standard.set(appearance, forKey: "appearance"); applyAppearance() } }
    @Published var speak: Bool { didSet { UserDefaults.standard.set(speak, forKey: "speak") } }
    @Published var shortcut: String { didSet { UserDefaults.standard.set(shortcut, forKey: "shortcut") } }
    @Published var useMicrophone: Bool { didSet { UserDefaults.standard.set(useMicrophone, forKey: "useMicrophone") } }
    @Published var useScreen: Bool { didSet { UserDefaults.standard.set(useScreen, forKey: "useScreen") } }
    @Published var useAccessibility: Bool { didSet { UserDefaults.standard.set(useAccessibility, forKey: "useAccessibility") } }
    @Published var permissionsRevision = 0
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
    private var windowFeed: Task<Void, Never>?
    private var inferredSteps = false
    private var nativeOnly = false
    private var controlAccess = false

    private func stopWindowFeed() {
        windowFeed?.cancel(); windowFeed = nil; streamingWindow = false
        liveScreen.stop()
    }
    private func startWindowFeed(id: UUID) {
        guard activeListening, liveWindow, includeScreen, useScreen, useMicrophone, Access.microphone.granted, Access.screen.granted else { return }
        windowFeed?.cancel()
        windowFeed = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.listeningID == id, self.activeListening else { return }
                guard self.liveWindow, self.useScreen, self.includeScreen,
                      self.useMicrophone, Access.microphone.granted, Access.screen.granted else {
                    self.stopWindowFeed(); return
                }
                if let pid = self.lastPID, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                    let title = self.useAccessibility && Access.accessibility.granted ?
                        Desktop.focusedWindow(pid).map { Desktop.string($0, kAXTitleAttribute) } ?? "" : ""
                    await self.liveScreen.start(pid: pid, title: title, vision: self.profile.vision)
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
    @Published var hearingWake = false
    @Published var listeningStatus = ""
    var bubbleVisible = false
    var onShowBubble: (() -> Void)?
    private var activeSpeech: ActiveSpeechSession?
    private var listeningTask: Task<Void, Never>?
    private var listeningID = UUID()
    private var memory = ConversationMemory()
    func clearConversation() { cancel(); memory.clear(); prompt = ""; response = ""; activeTranscript = "" }
    private let speech = AVSpeechSynthesizer()
    init() {
        let h = MacHardware(), defaults = UserDefaults.standard
        profile = ModelProfile.all.first { $0.id == defaults.string(forKey: "profile") } ??
            ModelProfile.recommended(ramGB: h.ram, freeGB: h.disk, appleSilicon: h.silicon) ?? .essential
        appearance = defaults.string(forKey: "appearance") ?? "System"
        speak = defaults.object(forKey:"speak") as? Bool ?? false
        shortcut = defaults.string(forKey:"shortcut") ?? "Option + Space"
        useMicrophone = defaults.object(forKey:"useMicrophone") as? Bool ?? true
        useScreen = defaults.object(forKey:"useScreen") as? Bool ?? true
        useAccessibility = defaults.object(forKey:"useAccessibility") as? Bool ?? true
        includeScreen = WindowContextPreference.read(defaults)
    }
    func applyAppearance() {
        NSApp.appearance = appearance == "System" ? nil : NSAppearance(named: appearance == "Dark" ? .darkAqua : .aqua)
    }
    func permissionEnabled(_ access: Access) -> Bool {
        switch access { case .microphone: return useMicrophone; case .screen: return useScreen; case .accessibility: return useAccessibility }
    }
    func setPermission(_ access: Access, enabled: Bool) {
        switch access { case .microphone: useMicrophone = enabled; case .screen: useScreen = enabled; case .accessibility: useAccessibility = enabled }
        if !enabled { if access == .microphone { stopActiveListening() }; cancel(); if access == .screen { stopWindowFeed() } }
        else { Task { await access.request(); permissionsRevision += 1 } }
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
        } catch { installError = error.localizedDescription; ready = false }
    }
    func install() {
        guard !installing, work == nil else { return }
        let selected = profile
        guard hardware.ram >= selected.minimumRAM else { installError = "Not enough memory for this profile."; return }
        installing = true; ready = false; installError = ""; progress = nil; installStatus = "Starting local runtime"
        installTask = Task {
            defer { installing = false; installTask = nil }
            do {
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
                var routerWarning = ""
                if !existing.contains(ModelProfile.router.model) {
                    do {
                        try await runtime.pull(.router) { [weak self] s, p in self?.installStatus = "Fast decisions · " + s; self?.progress = p }
                    } catch {
                        try Task.checkCancellation()
                        routerWarning = " · Decision download unavailable, using rules"
                    }
                }
                try Task.checkCancellation()
                try await runtime.installWhisper { [weak self] s, p in self?.installStatus = s; self?.progress = p }
                installStatus = "Testing local inference"; progress = nil
                _ = try runtime.executable("slipstream-whisper")
                try await runtime.health(selected)
                try Task.checkCancellation()
                UserDefaults.standard.set(selected.id, forKey: "profile")
                UserDefaults.standard.set(selected.id, forKey: "verifiedProfile")
                await refresh(); installStatus = "Local intelligence ready" + routerWarning; progress = 1
            } catch is CancellationError { installStatus = "Paused — resume whenever you're ready"; progress = nil }
            catch { installError = error.localizedDescription; installStatus = "Installation needs attention" }
        }
    }
    func choose(_ value: ModelProfile) {
        guard !installing, work == nil else { return }
        profile = value; UserDefaults.standard.set(value.id, forKey: "profile")
        ready = installedModels.contains(value.model) && whisperReady && UserDefaults.standard.string(forKey: "verifiedProfile") == value.id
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
    func toggleActiveListening() {
        if activeListening { stopActiveListening(); return }
        startListening(requestPermission: true)
    }
    private func startListening(requestPermission: Bool) {
        guard !activeListening else { return }
        guard phase == "idle", useMicrophone, !installing, work == nil, pending == nil else {
            notice = "Enable the microphone and finish the current task first."; return
        }
        let id = UUID(); listeningID = id
        activeListening = true; activeTranscript = ""; listeningStatus = "Starting microphone"
        listeningTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.listeningID == id {
                    self.stopWindowFeed(); self.activeListening = false; self.activeSpeech = nil; self.listeningTask = nil
                    self.inputLevel = 0; self.hearingWake = false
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
                            return self.installing || self.speech.isSpeaking
                        }, level: { [weak self] value in
                            guard let self, self.listeningID == id else { return }
                            if abs(self.inputLevel - value) > 0.01 { self.inputLevel = value }
                        }, status: { [weak self] value in
                            guard let self, self.listeningID == id else { return }
                            if self.listeningStatus != value { self.listeningStatus = value }
                        }, partial: { [weak self] text in
                            guard let self, self.listeningID == id else { return }
                            self.hearingWake = VoiceActivation.isWakeWord(text) || VoiceActivation.command(from: text) != nil
                            if self.bubbleVisible { self.activeTranscript = text }
                        }, utterance: { [weak self] text in
                            guard let self, self.listeningID == id, self.activeListening else { return }
                            self.hearingWake = false
                            self.handleUtterance(text)
                        })
                        break
                    } catch {
                        try Task.checkCancellation()
                        guard self.listeningID == id, Access.microphone.granted else { return }
                        if Date().timeIntervalSince(start) > 30 { retries = 0 }
                        guard retries < 3 else { throw error }
                        retries += 1
                        self.listeningStatus = "Reconnecting microphone"
                        try await Task.sleep(nanoseconds: UInt64(retries) * 600_000_000)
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
        listeningID = UUID(); stopWindowFeed()
        listeningTask?.cancel(); listeningTask = nil
        activeSpeech?.stop(); activeSpeech = nil
        inputLevel = 0; hearingWake = false
        activeListening = false; activeTranscript = ""; listeningStatus = ""
    }
    private func handleUtterance(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        // Discard unaddressed background speech before updating captions.
        if bubbleVisible { activeTranscript = clean }
        // In the background, require the assistant's name to avoid ambient requests.
        if VoiceActivation.isWakeWord(clean) {
            if phase == "idle" {
                onShowBubble?()
                activeTranscript = clean
                response = "I’m listening."
                NSSound(named: NSSound.Name("Pop"))?.play()
            }
            return
        }
        let addressed = VoiceActivation.command(from: clean)
        guard let command = addressed ?? (bubbleVisible ? clean : nil) else { return }
        let lower = command.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        if lower == "stop listening" { stopActiveListening(); return }
        if ["stop", "cancel", "stop task", "cancel action"].contains(lower) { cancel(); response = "Stopped."; return }
        if phase == "approval" {
            if lower == "confirm" || lower == "confirm action" { confirm() }
            else if lower == "cancel" || lower == "cancel action" { cancel() }
            return
        }
        guard phase == "idle", work == nil, pending == nil else { return }
        // Do not overwrite a separately typed draft.
        guard prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onShowBubble?()
        activeTranscript = clean
        prompt = String(command.prefix(4000))
        submit()
    }
    func submit() {
        let input = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, work == nil, pending == nil, pendingSteps.isEmpty, phase == "idle" else { return }
        let handoff = ControlHandoff.parse(input)
        let direct = WorkspacePlan.parse(input)
        let native = NativeCommand.parse(input)
        guard direct != nil || native != nil || (ready && !installing) else { onShowSetup?(); return }
        speech.stopSpeaking(at: .immediate)
        let token = UUID(); generation = token; phase = "thinking"; response = ""; prompt = ""
        execution = ExecutionSession(objective: input, maximumSteps: native == nil ? .max : 1)
        taskPID = lastPID
        nativeOnly = native != nil
        controlAccess = native != nil
        work = Task {
            defer { finishWork(token) }
            do {
                try Task.checkCancellation()
                if let handoff {
                    guard includeScreen, useAccessibility, Access.accessibility.granted else {
                        throw RuntimeError.message("Attach the window and grant Accessibility before combining app and control actions.")
                    }
                    try await runWorkspace(handoff.steps, inferred: false, approved: false, token: token, handoff: handoff)
                    return
                }
                if let direct {
                    try await runWorkspace(direct, inferred: false, approved: false, token: token)
                    return
                }
                if native == nil {
                    routingStatus = "Choosing action"
                    let prediction = hardware.ram >= 16 && installedModels.contains(ModelProfile.router.model) ? (try? await runtime.route(input)) : nil
                    try Task.checkCancellation()
                    guard generation == token else { return }
                    if let prediction, ToolIntent.isGoal(input), let tool = ToolIntent(rawValue: prediction) {
                        try await runWorkspace([tool.step], inferred: false, approved: false, token: token)
                        return
                    }
                    let route = IntentRoute.resolve(input, prediction: prediction.flatMap { IntentRoute(rawValue: $0) })
                    try Task.checkCancellation()
                    guard generation == token else { return }
                    controlAccess = route == .controls
                    if route == .workspace {
                        routingStatus = "Planning desktop steps"
                        let steps = (try? await runtime.plan(input, model: profile.model)) ?? []
                        try Task.checkCancellation()
                        guard generation == token else { return }
                        if !steps.isEmpty {
                            try await runWorkspace(steps, inferred: true, approved: false, token: token)
                            return
                        }
                    }
                    routingStatus = route == .controls ? "Checking controls" : "Thinking"
                }
                if native != nil && (!includeScreen || !useAccessibility || !Access.accessibility.granted) {
                    throw RuntimeError.message("Enable front-window context and Accessibility to use this command.")
                }
                try await proposeNext(token: token, native: native)
            } catch { if generation == token && !Task.isCancelled { response = error.localizedDescription; execution = nil } }
        }
    }
    private func runWorkspace(_ steps: [WorkspaceStep], inferred: Bool, approved: Bool, token: UUID, handoff: ControlHandoff? = nil) async throws {
        try Task.checkCancellation()
        guard generation == token, let task = execution else { return }
        switch ActionGate.workspace(steps, inferred: inferred) {
        case .block(let reason): throw RuntimeError.message(reason)
        case .confirm where !approved:
            inferredSteps = inferred; pendingSteps = steps; phase = "approval"
            onShowBubble?()
            if activeListening {
                let details = steps.map(\.summary).joined(separator: ". ")
                speech.speak(AVSpeechUtterance(string: details + ". Say confirm or cancel."))
            }
            return
        default: break
        }
        runningWorkspace = true
        defer { if generation == token { runningWorkspace = false } }
        let result = try await WorkspaceExecutor.run(steps, inferred: inferred, approved: approved) { [weak self] title in
            self?.routingStatus = title
        }
        try Task.checkCancellation()
        guard generation == token else { return }
        if let handoff {
            routingStatus = "Waiting for the target window"
            for _ in 0..<30 {
                try Task.checkCancellation()
                guard generation == token, useAccessibility, Access.accessibility.granted else { throw CancellationError() }
                if let app = NSWorkspace.shared.frontmostApplication,
                   app.bundleURL?.resolvingSymlinksInPath() == result.destination,
                   app.processIdentifier == lastPID, Desktop.focusedWindow(app.processIdentifier) != nil {
                    taskPID = app.processIdentifier
                    liveScreen.stop()
                    runningWorkspace = false
                    controlAccess = true
                    let exact = NativeCommand.parse(handoff.objective)
                    nativeOnly = exact != nil
                    execution = ExecutionSession(objective: handoff.objective)
                    response = result.summary
                    routingStatus = "Checking the new window"
                    try await proposeNext(token: token, native: exact)
                    return
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw RuntimeError.message(result.summary + " The target window did not gain focus. No control was used.")
        }
        response = result.summary; memory.record(question: task.objective, answer: result.summary)
        if activeListening || speak { speech.speak(AVSpeechUtterance(string: result.summary)) }
        execution = nil
    }
    private func finishWork(_ token: UUID) {
        if generation == token { work = nil; routingStatus = ""; if phase != "approval" { phase = "idle"; if windowFeed == nil { liveScreen.stop() } } }
    }
    private func proposeNext(token: UUID, native: NativeCommand? = nil) async throws {
        guard let task = execution else { return }
        var ctx = DesktopContext(text: "Front-window context is off. No desktop controls are available. Enable front-window context and Accessibility for computer actions.", targets: [], image: nil)
        let hasAccess = includeScreen && ((useScreen && Access.screen.granted) || (useAccessibility && Access.accessibility.granted))
        if controlAccess && (!includeScreen || !useAccessibility || !Access.accessibility.granted || taskPID == nil) {
            throw RuntimeError.message(!includeScreen ? "Turn on window context for this action." : taskPID == nil ? "Focus the app you want to control." : "Enable Accessibility for Slipstream to control this window.")
        }
        if includeScreen && (!hasAccess || taskPID == nil) {
            ctx = DesktopContext(text: "Window unavailable. Answer without screen data. Do not claim to see the window.", targets: [], image: nil)
        }
        if hasAccess, let pid = taskPID {
            guard pid == lastPID else { throw RuntimeError.message("The active application changed. Ask again.") }
            let title = useAccessibility && Access.accessibility.granted ? Desktop.focusedWindow(pid).map { Desktop.string($0, kAXTitleAttribute) } ?? "" : ""
            if windowFeed != nil && useScreen && native == nil {
                await liveScreen.start(pid: pid, title: title, vision: profile.vision)
            }
            try Task.checkCancellation()
            guard generation == token else { return }
            ctx = try await Desktop.collect(pid: pid, withVision: native == nil && profile.vision, includeScreen: true,
                                              allowScreen: native == nil && useScreen, allowAX: useAccessibility,
                                              liveObservation: liveScreen.observation(pid: pid, title: title))
        }
        try Task.checkCancellation()
        guard generation == token, !hasAccess || taskPID == nil || taskPID == lastPID else {
            throw RuntimeError.message("The active application changed while reading the window.")
        }
        let visibleContext = controlAccess ? ctx.text : ctx.text.components(separatedBy: "\n").filter { !$0.hasPrefix("Target ") }.joined(separator: "\n")
        let request = DecisionRequest(objective: task.objective, context: visibleContext, image: ctx.image, candidates: ctx.candidates, history: task.history, conversation: memory.context, allowsControls: controlAccess)
        let proposed: Proposal
        if let native {
            guard let exact = native.proposal(candidates: ctx.candidates) else {
                throw RuntimeError.message("No unique enabled control matches that exact label. Nothing was executed.")
            }
            proposed = exact
        } else if task.history.isEmpty, let exact = try ControlResolver.match(task.objective, candidates: request.candidates) {
            proposed = exact
            nativeOnly = true
        } else {
            let provider: any DecisionProvider = OllamaDecisionProvider(runtime: runtime, model: profile.model)
            proposed = try await provider.decide(request)
        }
        try Task.checkCancellation(); guard generation == token else { return }
        guard request.validated(proposed) else { throw RuntimeError.message("The local decision was invalid. Nothing further was executed.") }
        if proposed.action == .answer {
            let evidence = task.history.isEmpty ? "" : "Observed steps:\n" + task.history.joined(separator: "\n") + "\n\n"
            response = evidence + proposed.text
            memory.record(question: task.objective, answer: proposed.text)
            if speak || activeListening { speech.speak(AVSpeechUtterance(string: proposed.text)) }
            execution = nil
        } else if let target = ctx.targets.first(where: { $0.id == proposed.target }) {
            guard task.canPropose(proposed, label: target.label, scene: ctx.text.components(separatedBy: "\nOCR:").first ?? ctx.text) else { throw RuntimeError.message("Stopped because the same action returned to the same screen.") }
            guard lastPID == target.pid else { throw RuntimeError.message("The active application changed. Ask again.") }
            switch ActionGate.control(proposed, label: target.label, objective: task.objective) {
            case .block(let reason): throw RuntimeError.message(reason)
            case .allow:
                guard ctx.targets.filter({ $0.kind == target.kind && $0.label == target.label }).count == 1 else {
                    throw RuntimeError.message("More than one matching navigation control is visible.")
                }
                try await executeControl(proposed, target: target, token: token)
                return
            case .confirm: break
            }
            pending = proposed; pendingTarget = target; phase = "approval"; onShowBubble?()
            watchTarget(target, token: token)
            if activeListening { speech.speak(AVSpeechUtterance(string: "Ready to \(proposed.action == .press ? "press" : "edit") \(target.label). Say confirm or cancel.")) }
        }
    }
    private func watchTarget(_ target: DesktopTarget, token: UUID) {
        perception?.cancel()
        perception = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 750_000_000) } catch { return }
                guard generation == token, phase == "approval" else { return }
                guard useAccessibility, Access.accessibility.granted, lastPID == target.pid,
                      let window = Desktop.focusedWindow(target.pid), CFEqual(window, target.window),
                      Desktop.isStillValid(target) else {
                    cancel(); response = "The active control changed. Ask again."; return
                }
            }
        }
    }
    func confirm() {
        guard phase == "approval", work == nil else { return }
        if !pendingSteps.isEmpty {
            let steps = pendingSteps, inferred = inferredSteps, token = generation
            pendingSteps = []; phase = "thinking"
            work = Task {
                defer { finishWork(token) }
                do { try await runWorkspace(steps, inferred: inferred, approved: true, token: token) }
                catch { if generation == token && !Task.isCancelled { response = error.localizedDescription; execution = nil } }
            }
            return
        }
        guard let p = pending, let target = pendingTarget, useAccessibility else { return }
        perception?.cancel(); perception = nil
        pending = nil; pendingTarget = nil; phase = "thinking"
        let token = generation
        work = Task {
            defer { finishWork(token) }
            do { try await executeControl(p, target: target, token: token) }
            catch { if generation == token && !Task.isCancelled { response = error.localizedDescription; execution = nil } }
        }
    }
    private func executeControl(_ p: Proposal, target: DesktopTarget, token: UUID) async throws {
        try Task.checkCancellation()
        let before = try await Desktop.collect(pid: target.pid, withVision: false, includeScreen: true, allowScreen: false, allowAX: true)
        try Task.checkCancellation()
        guard generation == token, controlAccess, useAccessibility, lastPID == target.pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              before.targets.contains(where: { $0.kind == target.kind && $0.label == target.label && CFEqual($0.element, target.element) && CFEqual($0.window, target.window) }) else {
            throw RuntimeError.message("The active window or control changed. Ask again.")
        }
        var evidence = try Desktop.execute(target, proposal: p)
        if evidence == .unverified {
            // Poll only the explicitly selected application during this action.
            for _ in 0..<6 {
                try await Task.sleep(nanoseconds: 250_000_000)
                guard generation == token, useAccessibility, lastPID == target.pid else { throw CancellationError() }
                let after = try await Desktop.collect(pid: target.pid, withVision: false, includeScreen: true, allowScreen: false, allowAX: true)
                if after.text != before.text { evidence = .observedChange; break }
            }
        }
        try Task.checkCancellation(); guard generation == token else { return }
        execution?.record(p, label: target.label, evidence: evidence, scene: before.text)
        response = evidence == .verifiedText ? "Text inserted and verified in \(target.label)." :
            evidence == .observedChange ? "Pressed \(target.label). Window changed; task outcome not independently verified." :
            "macOS accepted the press on \(target.label), but no change was observed. Stopped."
        if !nativeOnly && evidence.permitsContinuation && execution?.canContinue == true {
            liveScreen.stop() // A pre-action frame cannot verify a new step.
            try await proposeNext(token: token)
        } else {
            execution = nil
        }
    }
    func cancel() {
        generation = UUID(); controlAccess = false; pendingSteps = []; runningWorkspace = false; routingStatus = ""; liveScreen.stop(); perception?.cancel(); perception = nil; work?.cancel(); work = nil; execution = nil; taskPID = nil
        speech.stopSpeaking(at: .immediate); pending = nil; pendingTarget = nil; phase = "idle"
    }
    func close() { stopActiveListening(); cancel(); memory.clear(); installTask?.cancel(); runtime.stop() }
}
