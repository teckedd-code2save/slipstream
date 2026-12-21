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
    @Published var includeScreen = false
    @Published var pending: Proposal?
    @Published var pendingTarget: DesktopTarget?
    @Published var lastPID: pid_t? {
        didSet {
            if oldValue != lastPID, let taskPID, taskPID != lastPID {
                liveScreen.stop()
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
    private var nativeOnly = false
    @Published var preferWhisper = UserDefaults.standard.bool(forKey: "preferWhisper") {
        didSet { UserDefaults.standard.set(preferWhisper, forKey: "preferWhisper") }
    }
    @Published var micLevel: Double?
    private var meter: Task<Void, Never>?
    private var recorder: AVAudioRecorder?
    private let liveSpeech = LiveSpeech()
    private var liveRecording = false
    @Published var liveTranscript = ""
    private var audio: URL?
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
    }
    func applyAppearance() {
        NSApp.appearance = appearance == "System" ? nil : NSAppearance(named: appearance == "Dark" ? .darkAqua : .aqua)
    }
    func permissionEnabled(_ access: Access) -> Bool {
        switch access { case .microphone: return useMicrophone; case .screen: return useScreen; case .accessibility: return useAccessibility }
    }
    func setPermission(_ access: Access, enabled: Bool) {
        switch access { case .microphone: useMicrophone = enabled; case .screen: useScreen = enabled; case .accessibility: useAccessibility = enabled }
        if !enabled { cancel(); if access != .microphone { includeScreen = false } }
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
                try await runtime.installWhisper { [weak self] s, p in self?.installStatus = s; self?.progress = p }
                installStatus = "Testing local inference"; progress = nil
                _ = try runtime.executable("whisper-cli")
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
    }
    func remove(_ value: ModelProfile) {
        guard !installing, work == nil else { return }
        Task { do { try await runtime.remove(value.model); await refresh() } catch { notice = error.localizedDescription } }
    }
    func toggleMic() {
        if phase == "listening" { finishRecording(); return }
        if work != nil || pending != nil { cancel(); return }
        guard !installing else { response = "Finish or pause model installation first."; return }
        guard useMicrophone else { response = "Microphone disabled in Settings."; return }
        speech.stopSpeaking(at: .immediate)
        let token = UUID(); generation = token; phase = "listening"; response = ""; liveTranscript = ""
        work = Task {
            defer { if generation == token { work = nil } }
            if !Access.microphone.granted { await Access.microphone.request() }
            guard generation == token, !Task.isCancelled else { return }
            guard Access.microphone.granted, useMicrophone else { response = "Grant microphone access in Settings."; phase = "idle"; return }
            do {
                var started = false
                if !preferWhisper || !whisperReady {
                    started = (try? await self.liveSpeech.start { [weak self] text in
                        guard self?.generation == token else { return }
                        self?.liveTranscript = text
                    }) == true
                }
                guard generation == token, !Task.isCancelled else { if started { liveSpeech.stop() }; return }
                if started { liveRecording = true; return }
                guard whisperReady else { response = "Offline speech is unavailable. Install Whisper in Setup."; phase = "idle"; return }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("slipstream-\(UUID().uuidString).wav")
                let r = try AVAudioRecorder(url: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false])
                r.isMeteringEnabled = true
                guard r.prepareToRecord(), r.record() else {
                    try? FileManager.default.removeItem(at: file)
                    throw RuntimeError.message("Recording failed. Check Sound → Input and Microphone permissions.")
                }
                recorder = r; audio = file
                micLevel = 0
                meter = Task { [weak self, weak r] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                        guard let self, self.generation == token, let r, self.recorder === r else { return }
                        r.updateMeters()
                        self.micLevel = min(1, max(0, (Double(r.averagePower(forChannel: 0)) + 60) / 60))
                    }
                }
            } catch { response = error.localizedDescription; phase = "idle" }
        }
    }
    func finishRecording() {
        if work != nil { cancel(); return }
        if liveRecording {
            liveRecording = false; liveSpeech.endInput(); phase = "transcribing"
            let token = generation
            work = Task {
                defer { if generation == token { liveSpeech.stop(); liveTranscript = ""; finishWork(token) } }
                for _ in 0..<20 {
                    if liveSpeech.final || liveSpeech.failed { break }
                    do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                }
                guard generation == token, !Task.isCancelled else { return }
                let text = liveSpeech.latest.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { response = "No speech recognized. Try Settings → Voice → Use Whisper for recording." }
                else { prompt = text; response = liveSpeech.final ? "Review the transcript, then press Return." : "Partial transcript — review before submitting." }
            }
            return
        }
        meter?.cancel(); meter = nil; micLevel = nil
        let duration = recorder?.currentTime ?? 0
        recorder?.stop(); recorder = nil
        guard let file = audio else { phase = "idle"; return }
        audio = nil
        guard duration >= 0.35 else {
            try? FileManager.default.removeItem(at: file)
            response = "Recording was too short. Tap the mic, speak, then tap Stop."
            phase = "idle"; return
        }
        let token = UUID(); generation = token; phase = "transcribing"
        work = Task {
            defer { try? FileManager.default.removeItem(at: file); if generation == token { work = nil; if phase != "approval" { phase = "idle"; liveScreen.stop() } } }
            do { let text = try await runtime.transcribe(file); try Task.checkCancellation(); guard generation == token else { return }
                prompt = text; response = "Review the transcript, then press Return."
            } catch { if generation == token && !Task.isCancelled { response = error.localizedDescription } }
        }
    }
    func submit() {
        let input = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, work == nil, pending == nil, phase != "listening" else { return }
        let native = NativeCommand.parse(input)
        guard native != nil || (ready && !installing) else { onShowSetup?(); return }
        speech.stopSpeaking(at: .immediate)
        let token = UUID(); generation = token; phase = "thinking"; response = ""; prompt = ""
        execution = ExecutionSession(objective: input, maximumSteps: native == nil ? 4 : 1)
        taskPID = lastPID
        nativeOnly = native != nil
        work = Task {
            defer { finishWork(token) }
            do {
                if case .openApplication(let bundle)? = native {
                    if bundle == "com.apple.finder" {
                        guard NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) else {
                            throw RuntimeError.message("Finder could not open your home folder.")
                        }
                        response = "Opened Finder."; execution = nil; return
                    }
                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
                        throw RuntimeError.message("That application is not installed.")
                    }
                    let application = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                    try Task.checkCancellation(); guard generation == token else { return }
                    response = application.isTerminated ? "The application exited." : "Opened \(application.localizedName ?? "application")."
                    execution = nil
                } else {
                    if native != nil && (!includeScreen || !useAccessibility || !Access.accessibility.granted) {
                        throw RuntimeError.message("Enable front-window context and Accessibility to use this command.")
                    }
                    try await proposeNext(token: token, native: native)
                }
            } catch { if generation == token && !Task.isCancelled { response = error.localizedDescription; execution = nil } }
        }
    }
    private func finishWork(_ token: UUID) {
        if generation == token { work = nil; if phase != "approval" { phase = "idle"; liveScreen.stop() } }
    }
    private func proposeNext(token: UUID, native: NativeCommand? = nil) async throws {
        guard let task = execution else { return }
        var ctx = DesktopContext(text: "Screen context off.", targets: [], image: nil)
        if includeScreen && (useScreen || useAccessibility), let pid = taskPID {
            let title = useAccessibility && Access.accessibility.granted ? Desktop.focusedWindow(pid).map { Desktop.string($0, kAXTitleAttribute) } ?? "" : ""
            if useScreen && native == nil {
                await liveScreen.start(pid: pid, title: title, vision: profile.vision)
            }
            try Task.checkCancellation()
            guard generation == token else { return }
            ctx = try await Desktop.collect(pid: pid, withVision: native == nil && profile.vision, includeScreen: true,
                                              allowScreen: native == nil && useScreen, allowAX: useAccessibility,
                                              liveObservation: liveScreen.observation(pid: pid, title: title))
        }
        try Task.checkCancellation()
        let request = DecisionRequest(objective: task.objective, context: ctx.text, image: ctx.image, candidates: ctx.candidates, history: task.history)
        let proposed: Proposal
        if let native {
            guard let exact = native.proposal(candidates: ctx.candidates) else {
                throw RuntimeError.message("No unique enabled control matches that exact label. Nothing was executed.")
            }
            proposed = exact
        } else {
            let provider: any DecisionProvider = OllamaDecisionProvider(runtime: runtime, model: profile.model)
            proposed = try await provider.decide(request)
        }
        try Task.checkCancellation(); guard generation == token else { return }
        guard request.validated(proposed) else { throw RuntimeError.message("The local decision was invalid. Nothing further was executed.") }
        if proposed.action == .answer {
            let evidence = task.history.isEmpty ? "" : "Observed steps:\n" + task.history.joined(separator: "\n") + "\n\n"
            response = evidence + proposed.text
            if speak { speech.speak(AVSpeechUtterance(string: proposed.text)) }
            execution = nil
        } else if let target = ctx.targets.first(where: { $0.id == proposed.target }) {
            guard task.canPropose(proposed, label: target.label) else { throw RuntimeError.message("Stopped: repeated action or step limit. Check the application.") }
            guard lastPID == target.pid else { throw RuntimeError.message("The active application changed. Ask again.") }
            pending = proposed; pendingTarget = target; phase = "approval"
            watchTarget(target, token: token)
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
        guard phase == "approval", work == nil, let p = pending, let target = pendingTarget, useAccessibility else { return }
        perception?.cancel(); perception = nil
        pending = nil; pendingTarget = nil; phase = "thinking"
        let token = generation
        work = Task {
            defer { finishWork(token) }
            do {
                let before = try await Desktop.collect(pid: target.pid, withVision: false, includeScreen: true, allowScreen: false, allowAX: true)
                try Task.checkCancellation()
                guard generation == token, useAccessibility, lastPID == target.pid,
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
                execution?.record(p, label: target.label, evidence: evidence)
                response = evidence == .verifiedText ? "Text inserted and verified in \(target.label)." :
                    evidence == .observedChange ? "Pressed \(target.label). Window changed; task outcome not independently verified." :
                    "macOS accepted the press on \(target.label), but no change was observed. Stopped."
                if !nativeOnly && evidence.permitsContinuation && execution?.canContinue == true {
                    try await proposeNext(token: token)
                } else {
                    execution = nil
                }
            } catch { if generation == token && !Task.isCancelled { response = error.localizedDescription; execution = nil } }
        }
    }
    func cancel() {
        meter?.cancel(); meter = nil; micLevel = nil
        generation = UUID(); liveScreen.stop(); perception?.cancel(); perception = nil; work?.cancel(); work = nil; execution = nil; taskPID = nil; recorder?.stop(); recorder = nil
        if let audio { try? FileManager.default.removeItem(at: audio) }; audio = nil
        liveSpeech.stop(); liveRecording = false; liveTranscript = ""; speech.stopSpeaking(at: .immediate); pending = nil; pendingTarget = nil; phase = "idle"
    }
    func close() { cancel(); installTask?.cancel(); runtime.stop() }
}
