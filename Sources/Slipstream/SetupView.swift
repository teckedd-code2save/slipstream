import SwiftUI
import SlipstreamCore

struct SetupView: View {
    @ObservedObject var state: AssistantState
    private var page: Int {
        get { state.setupPage }
        nonmutating set { state.setupPage = newValue }
    }
    private var _custom = State(initialValue: false)
    private var custom: Bool {
        get { _custom.wrappedValue }
        nonmutating set { _custom.wrappedValue = newValue }
    }
    private let steps = ["Welcome","Your Mac","Set up","Permissions","Ready"]
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 15) {
                pageContent
                Divider()
                navigation
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        }.glass(22).frame(width: 850, height: 640).tint(lavender)
            .task { await state.refresh() }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in state.refreshAccess() }
    }
    private var sidebar: some View {
        VStack(alignment:.leading,spacing:20) {
                VStack(spacing:9) {
                    BrandLogo(size:64)
                    Text("Slipstream").font(.system(size:23,weight:.semibold))
                    Text("Your local AI assistant").font(.system(size:12)).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity).padding(.top,28).padding(.bottom,15)
                ForEach(steps.indices,id:\.self) { i in
                    HStack(spacing:10) {
                        ZStack { Circle().fill(i <= page ? lavender.opacity(0.85) : Color.primary.opacity(0.10)).frame(width:23,height:23)
                            if i < page { Image(systemName:"checkmark").font(.system(size:11,weight:.semibold)).foregroundStyle(.white) }
                            else { Text("\(i+1)").font(.system(size:12,weight:.medium)) }
                        }
                        Text(steps[i]).font(.system(size:13,weight:i == page ? .semibold : .regular)).lineLimit(1).fixedSize(horizontal:true,vertical:false)
                        Spacer()
                    }.padding(.horizontal,12).padding(.vertical,7).background(i == page ? Color.primary.opacity(0.10) : Color.clear,in:Capsule())
                }
                Spacer()
            }.padding(20).frame(width:205).background(.primary.opacity(0.035))
    }
    @ViewBuilder private var pageContent: some View {
        Group {
                    switch page {
                    case 0:
                        SectionTitle(title:"Meet Slipstream",subtitle:"Your own local assistant. No account or API key.")
                        Spacer()
                        VStack(spacing:18) {
                            BrandLogo(size:106,glow:true)
                            Text("Intelligence within reach.").font(.system(size:24,weight:.medium))
                            Text("Speak or type. Understand your screen and act with your approval. Stay on your Mac.").multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth:370)
                        }.frame(maxWidth:.infinity)
                        Spacer()
                    case 1:
                        SectionTitle(title:"Your Mac",subtitle:"We'll choose models suited to your hardware.")
                        hardware
                        GlassGroup { Text("Recommended profile").font(.headline); Text(state.profile.name + " · " + state.profile.model).foregroundStyle(.secondary).padding(.top,6) }
                        Spacer()
                    case 2:
                        SectionTitle(title:"Set up Slipstream",subtitle:"Prepare a local AI setup optimized for your Mac.")
                        hardware
                        models
                        GlassGroup {
                            HStack(spacing:10) {
                                Image(systemName:"arrow.down.to.line").font(.system(size:20)).foregroundStyle(lavender)
                                VStack(alignment:.leading,spacing:5) {
                                    Text(state.installStatus.isEmpty ? "Install local models" : state.installStatus).font(.system(size:13,weight:.semibold))
                                    if state.installing {
                                        if let progress = state.progress { ProgressView(value:progress).tint(lavender) } else { ProgressView().controlSize(.small) }
                                    } else if !state.installError.isEmpty { Text(state.installError).font(.caption).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
                                    else if state.ready { Label("Existing local models ready",systemImage:"checkmark.circle.fill").foregroundStyle(.green).font(.caption) }
                                    else if state.installedModels.contains(state.profile.model) { Text("Model already downloaded. Slipstream will reuse it and verify the installation.").font(.caption).foregroundStyle(.secondary) }
                                    else { Text("Model downloads require internet. Retry resumes partial downloads.").font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                if state.installing { Button("Pause") { state.installTask?.cancel() } }
                                else if !state.ready { Button(state.installError.isEmpty ? "Install" : "Retry") { state.install() }.buttonStyle(.borderedProminent).tint(lavender) }
                            }
                        }
                        Spacer(minLength:0)
                    case 3:
                        SectionTitle(title:"Permissions",subtitle:"Allow only the capabilities you want to use.")
                        GlassGroup { PermissionRows(state:state) }
                        Toggle("Listen on launch with microphone access (no wake word needed)", isOn: $state.listenOnLaunch)
                            .toggleStyle(.switch).tint(lavender)
                        Text("You can change these later in Settings. macOS controls system permission grants.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    default:
                        SectionTitle(title:"You're ready",subtitle:"Your local intelligence is ready to work.")
                        Spacer()
                        VStack(spacing:15) { BrandLogo(size:100,glow:true); Label("Local models ready",systemImage:"checkmark.circle.fill").foregroundStyle(.green); Text(state.shortcut == "Option + Space" ? "⌥ Space" : "⌃ Space").font(.system(size:24,weight:.medium)).padding(12).background(.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:12)); Text("Summon Slipstream from anywhere.").foregroundStyle(.secondary) }.frame(maxWidth:.infinity)
                        Spacer()
                    }
                }
    }
    private var navigation: some View {
        HStack {
                    if page > 0 { Button("Back") { page -= 1 }.disabled(state.installing) }
                    Spacer()
                    Button { if page < 4 { page += 1 } else { state.onReady?() } } label: { Label(page == 4 ? "Start Slipstream" : "Continue",systemImage:"arrow.right").padding(.horizontal,8) }
                        .buttonStyle(.borderedProminent).tint(lavender).disabled(page == 2 && !state.ready || state.installing)
                }
    }
    var hardware: some View {
        GlassGroup {
            HStack(spacing:18) {
                Image(systemName:"laptopcomputer").font(.system(size:44,weight:.light)).foregroundStyle(.secondary)
                VStack(alignment:.leading,spacing:8) {
                    Text("Your Mac").font(.headline)
                    Text(state.hardware.silicon ? "Apple Silicon" : "Intel Mac").foregroundStyle(.secondary).font(.caption)
                    HStack(spacing:8) {
                        chip("memorychip","\(state.hardware.ram) GB")
                        chip("internaldrive","\(Int(state.hardware.disk)) GB free")
                        chip("bolt",state.hardware.acceleration)
                    }
                }
                Spacer()
            }
        }
    }
    func chip(_ icon:String,_ text:String) -> some View { Label(text,systemImage:icon).font(.caption).padding(.horizontal,8).padding(.vertical,5).background(.primary.opacity(0.08),in:Capsule()) }
    var models: some View {
        GlassGroup {
            HStack { VStack(alignment:.leading,spacing:4) { Text("Recommended setup").font(.headline); Text(state.profile.name + " · estimated download").foregroundStyle(.secondary).font(.caption) }; Spacer(); Button(custom ? "Done" : "Customize…") { custom.toggle() }.disabled(state.installing) }
            if custom {
                Picker("Profile",selection:Binding(get:{state.profile.id},set:{id in if let p = ModelProfile.all.first(where:{$0.id == id}) { state.choose(p) } })) {
                    ForEach(ModelProfile.all) { p in Text(p.name + " — " + p.model).tag(p.id) }
                }.padding(.vertical,8).disabled(state.installing)
            }
            Divider().padding(.vertical,6)
            modelRow("cube","Decisions and replies",state.profile.model,String(format:"%.1f GB",state.profile.diskGB))
            modelRow("waveform","Speech recognition","Whisper Base","148 MB")
            Divider()
            modelRow("photo","Vision",state.profile.vision ? "Shared multimodal model" : "Apple Vision OCR","Included")
            Divider()
        }
    }
    func modelRow(_ icon:String,_ role:String,_ model:String,_ size:String) -> some View {
        HStack(spacing:10) { Image(systemName:icon).frame(width:18); Text(role).font(.system(size:12,weight:.medium)).frame(width:135,alignment:.leading); Text(model).font(.system(size:12)).foregroundStyle(.secondary); Spacer(); Text(size).font(.caption).foregroundStyle(.secondary) }.padding(.vertical,7)
    }
}
