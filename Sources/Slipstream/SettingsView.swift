import SwiftUI
import SlipstreamCore

struct SettingsView: View {
    @ObservedObject var state: AssistantState
    @AppStorage("preferAppleSpeech") private var preferApple = false
    private var tab: String {
        get { state.settingsTab }
        nonmutating set { state.settingsTab = newValue }
    }
    @State private var removal: ModelProfile?
    private let tabs = [("General","gearshape"),("Models","cpu"),("Voice","waveform"),("Privacy","checkmark.shield"),("About","info.circle")]
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:12) {
                HStack(spacing:10) { BrandLogo(size:38); Text("Slipstream").font(.system(size:20,weight:.semibold)) }.padding(.top,34).padding(.bottom,16)
                ForEach(tabs,id:\.0) { item in
                    Button { tab = item.0 } label: {
                        HStack(spacing:12) { Image(systemName:item.1).font(.system(size:17)).frame(width:22); Text(item.0).font(.system(size:14,weight:tab == item.0 ? .medium : .regular)); Spacer() }
                            .padding(10).background(tab == item.0 ? lavender.opacity(0.20) : .clear,in:RoundedRectangle(cornerRadius:10)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Spacer()
            }.padding(20).frame(width:190).background(.primary.opacity(0.04))
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:15) {
                    switch tab {
                    case "General": general
                    case "Models": models
                    case "Voice": voice
                    case "Privacy": privacy
                    default: about
                    }
                    if !state.notice.isEmpty { Text(state.notice).foregroundStyle(.secondary).font(.caption) }
                }.padding(26)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }.glass(22).frame(width:850,height:650).tint(lavender)
            .task { await state.refresh() }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in state.refreshAccess() }
            .confirmationDialog("Remove local model?",isPresented:Binding(get:{removal != nil},set:{if !$0 {removal = nil}}),titleVisibility:.visible) {
                Button("Remove",role:.destructive) { if let p = removal { state.remove(p) }; removal = nil }
                Button("Cancel",role:.cancel) { removal = nil }
            } message: { Text("The downloaded model can be installed again.") }
    }
    var general: some View {
        VStack(alignment:.leading,spacing:15) {
            SectionTitle(title:"General",subtitle:"Core settings for Slipstream.")
            GlassGroup {
                LineRow(title:"Launch at login") { Toggle("Launch at login",isOn:Binding(get:{state.loginStatus},set:{state.setLogin($0)})).labelsHidden().toggleStyle(.switch) }
                Divider()
                LineRow(title:"Activation shortcut") { Picker("Activation shortcut",selection:$state.shortcut) { Text("⌥ Space").tag("Option + Space"); Text("⌃ Space").tag("Control + Space") }.labelsHidden().frame(width:150) }
                Divider()
                LineRow(title:"Appearance") { Picker("Appearance",selection:$state.appearance) { ForEach(["System","Light","Dark"],id:\.self) { Text($0) } }.labelsHidden().pickerStyle(.segmented).frame(width:220) }
            }
            GlassGroup {
                Text("System access").font(.headline); Text("Permissions that let Slipstream see, hear and act on your Mac.").foregroundStyle(.secondary).font(.caption).padding(.bottom,10)
                PermissionRows(state:state)
            }
            GlassGroup {
                Text("Inference").font(.headline); Text("Choose how Slipstream uses intelligence.").foregroundStyle(.secondary).font(.caption)
                LineRow(title:"Local inference") { if state.ready { Label("Ready",systemImage:"checkmark.circle").foregroundStyle(.green) }
                    else { Button("Set up") { state.onShowSetup?() }.buttonStyle(.borderless) } }
                Divider()
                LineRow(title:"Cloud inference") { Text("Not available in this release").foregroundStyle(.secondary).font(.caption) }
            }
        }
    }
    var models: some View {
        VStack(alignment:.leading,spacing:15) {
            SectionTitle(title:"Models",subtitle:"Choose the executor model for planning and screen interaction.")
            GlassGroup {
                ForEach(ModelProfile.all) { p in
                    HStack {
                        VStack(alignment:.leading,spacing:4) { Text(p.name).font(.headline); Text(p.model + " · " + String(format:"%.1f GB",p.diskGB)).font(.caption).foregroundStyle(.secondary); Text(p.vision ? "Text and vision" : "Text + native OCR").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if state.installedModels.contains(p.model) { Button("Remove") { removal = p }.disabled(state.installing || state.work != nil) }
                        Button(state.profile == p ? (state.ready ? "Active" : "Selected") : "Select") { state.choose(p) }.disabled(state.profile == p || state.installing || state.work != nil || (!state.installedModels.contains(p.model) && !p.supported(ramGB:state.hardware.ram,freeGB:state.hardware.disk)))
                    }.padding(.vertical,8)
                    if p != ModelProfile.all.last { Divider() }
                }
            }
            GlassGroup {
                if state.installedModels.contains(ModelProfile.router.model) {
                    LineRow(title:"Unused Qwen 0.5B") {
                        Button("Remove") { removal = .router }.disabled(state.installing || state.work != nil)
                    }
                    Divider()
                }
                LineRow(title:"Whisper Small") { Text(state.whisperReady ? "Installed" : "Not installed").foregroundStyle(.secondary) }
            }
            GlassGroup {
                Text(state.installStatus.isEmpty ? "Install selected profile" : state.installStatus).font(.headline)
                if let progress = state.progress { ProgressView(value:progress).tint(lavender) } else if state.installing { ProgressView().controlSize(.small) }
                if !state.installError.isEmpty { Text(state.installError).foregroundStyle(.red).font(.caption) }
                HStack { Spacer(); if state.installing { Button("Pause") { state.installTask?.cancel() } } else { Button(state.ready ? "Recheck" : "Install & verify") { state.install() }.buttonStyle(.borderedProminent) } }
            }
        }
    }
    var voice: some View {
        VStack(alignment:.leading,spacing:15) {
            SectionTitle(title:"Voice",subtitle:"Speak naturally, with on-device transcription.")
                .onChange(of: preferApple) { _, _ in state.restartSpeechEngine() }
            GlassGroup {
                LineRow(title:"Listen on launch") { Toggle("Listen on launch",isOn:$state.listenOnLaunch).labelsHidden().toggleStyle(.switch) }
                Divider()
                LineRow(title:"Show listening waveform") {
                    Toggle("Show listening waveform", isOn:$state.showListeningDock).labelsHidden().toggleStyle(.switch)
                }
                Divider()
                LineRow(title:"Require wake phrase in background") {
                    Toggle("Require wake phrase in background", isOn:$state.requireWakePhrase).labelsHidden().toggleStyle(.switch)
                }
                Text(state.requireWakePhrase ? "Say “Hey Slippy” in the background. Speak directly while the bubble is open." : "Speak directly while listening, even with the waveform hidden. Nearby voices can trigger requests.").font(.caption).foregroundStyle(.secondary)
                Divider(); LineRow(title:"Window context for voice and text") { Toggle("Window context for voice and text",isOn:$state.includeScreen).labelsHidden().toggleStyle(.switch) }
                Divider(); LineRow(title:"Stream window while listening") {
                    Toggle("Stream window while listening",isOn:$state.liveWindow).labelsHidden().toggleStyle(.switch)
                        .disabled(!state.includeScreen || !state.useScreen)
                }
                Text("Tracks the active app even when the bubble is hidden. Only the latest frame stays in memory. Stop listening to end the stream.").font(.caption).foregroundStyle(.secondary)
                Divider(); LineRow(title:"Speech model") { Picker("Speech model",selection:$preferApple) { Text("Whisper Live").tag(false); Text("Apple Speech").tag(true) }.labelsHidden().frame(width:180).foregroundStyle(.secondary) }
                Divider(); LineRow(title:"Microphone") { Text("System default").foregroundStyle(.secondary) }
            }
            Text("Use the menu bar to stop or restart listening. Speech is transcribed and submitted automatically after a pause. Say confirm or cancel for proposed actions. Stop listening from the menu bar at any time.").foregroundStyle(.secondary).font(.caption)
        }
    }
    var privacy: some View {
        VStack(alignment:.leading,spacing:15) {
            SectionTitle(title:"Privacy",subtitle:"Your screen and voice stay on your Mac.")
            GlassGroup {
                PermissionRows(state:state)
                Divider()
                LineRow(title:"Confirmation") { Label("Inferred plans and sensitive controls",systemImage:"lock").foregroundStyle(.secondary) }
                Divider()
                LineRow(title:"Screen context") { Text(!state.includeScreen ? "Off" : state.liveWindow && state.useScreen ? "Live during voice sessions" : "Per request").foregroundStyle(.secondary) }
            }
            Text("Conversation context is held in memory only and can be cleared from the menu bar. No persistent chat history or telemetry. Web searches send the query to Google in your browser. Runtime and model downloads contact their publishers. Inference is loopback-only. The operating system's microphone, screen and accessibility permissions can be revoked in System Settings.").font(.caption).foregroundStyle(.secondary)
        }
    }
    var about: some View {
        VStack(alignment:.leading,spacing:15) {
            SectionTitle(title:"About",subtitle:"Open-source desktop intelligence.")
            GlassGroup { HStack { BrandLogo(size:60); VStack(alignment:.leading) { Text("Slipstream").font(.title2); Text(SlipstreamBuild.label).foregroundStyle(.secondary) }; Spacer() } }
            Link("Source code and releases",destination:URL(string:"https://github.com/teckedd-code2save/slipstream")!)
        }
    }
}
