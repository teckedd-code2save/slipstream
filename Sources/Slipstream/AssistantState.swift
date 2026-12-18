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
    @Published var prompt = ""
    @Published var response = ""
    @Published var includeScreen = false
    @Published var pending: Proposal?
    @Published var pendingTarget: DesktopTarget?
    @Published var lastPID: pid_t?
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
    private var recorder: AVAudioRecorder?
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
        guard selected.supported(ramGB: hardware.ram, freeGB: hardware.disk) else { installError = "Not enough memory or available disk space."; return }
        installing = true; ready = false; installError = ""; progress = nil; installStatus = "Starting local runtime"
        installTask = Task {
            defer { installing = false; installTask = nil }
            do {
                try await runtime.pull(selected) { [weak self] s, p in self?.installStatus = "\(selected.model): \(s)"; self?.progress = p }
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
        guard ready, !installing else { onShowSetup?(); return }
        guard useMicrophone else { response = "Microphone disabled in Settings."; return }
        Task {
            if !Access.microphone.granted { await Access.microphone.request() }
            guard Access.microphone.granted, useMicrophone else { response = "Grant microphone access in Settings."; return }
            do {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("slipstream-\(UUID().uuidString).wav")
                let r = try AVAudioRecorder(url: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false])
                guard r.record() else { throw RuntimeError.message("Microphone recording could not start.") }
                recorder = r; audio = file; phase = "listening"; response = ""
            } catch { response = error.localizedDescription }
        }
    }
    func finishRecording() {
        recorder?.stop(); recorder = nil
        guard let file = audio else { phase = "idle"; return }
        audio = nil
        let token = UUID(); generation = token; phase = "transcribing"
        work = Task {
            defer { try? FileManager.default.removeItem(at: file); if generation == token { work = nil; if phase != "approval" { phase = "idle" } } }
            do { let text = try await runtime.transcribe(file); try Task.checkCancellation(); guard generation == token else { return }
                prompt = text; response = "Review the transcript, then press Return."
            } catch { if generation == token && !Task.isCancelled { response = error.localizedDescription } }
        }
    }
    func submit() {
        let input = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, work == nil, pending == nil, phase != "listening" else { return }
        guard ready, !installing else { onShowSetup?(); return }
        speech.stopSpeaking(at: .immediate)
        let token = UUID(); generation = token; phase = "thinking"; response = ""; prompt = ""
        let screen = includeScreen && (useScreen || useAccessibility)
        let pid = lastPID
        work = Task {
            defer { if generation == token { work = nil; if phase != "approval" { phase = "idle" } } }
            do {
                var ctx = DesktopContext(text: "Screen context off.", targets: [], image: nil)
                if screen, let pid { ctx = try await Desktop.collect(pid: pid, withVision: profile.vision, includeScreen: true, allowScreen: useScreen, allowAX: useAccessibility) }
                try Task.checkCancellation()
                let proposed = try await runtime.propose(model: profile.model, instruction: input, context: ctx.text, image: ctx.image)
                try Task.checkCancellation(); guard generation == token else { return }
                guard proposed.validate(allowed: Dictionary(uniqueKeysWithValues: ctx.targets.map { ($0.id,$0.kind) })) else { throw RuntimeError.message("The local model returned an invalid action. Nothing was executed.") }
                if proposed.action == .answer { response = proposed.text; if speak { speech.speak(AVSpeechUtterance(string: proposed.text)) } }
                else if let target = ctx.targets.first(where: { $0.id == proposed.target }) {
                    pending = proposed; pendingTarget = target; phase = "approval"
                }
            } catch { if generation == token && !Task.isCancelled { response = error.localizedDescription } }
        }
    }
    func confirm() {
        guard phase == "approval", let p = pending, let target = pendingTarget, useAccessibility else { return }
        pending = nil; pendingTarget = nil; phase = "idle"
        do { response = try Desktop.execute(target, proposal: p) } catch { response = error.localizedDescription }
    }
    func cancel() {
        generation = UUID(); work?.cancel(); work = nil; recorder?.stop(); recorder = nil
        if let audio { try? FileManager.default.removeItem(at: audio) }; audio = nil
        speech.stopSpeaking(at: .immediate); pending = nil; pendingTarget = nil; phase = "idle"
    }
    func close() { cancel(); installTask?.cancel(); runtime.stop() }
}
