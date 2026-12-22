import SwiftUI
import AppKit

private struct VoiceWave: View {
    let level: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var history = Array(repeating: 0.0, count: 6)
    private func bar(_ index: Int) -> some View {
        let distance: Int = Swift.abs(index - 5)
        let amplitude: Double = reduceMotion ? 0.0 : history[distance]
        let height: CGFloat = 3.0 + CGFloat(amplitude) * CGFloat(23 - distance * 3)
        let tint: Color = lavender.opacity(1.0 - Double(distance) * 0.1)
        return Capsule().fill(tint).frame(width: 3, height: height)
    }

    private func update(_ sample: Double) {
        var next = history
        next.removeLast()
        next.insert(sample, at: 0)
        if sample < 0.02 { next = Array(repeating: 0.0, count: 6) }
        history = next
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<11, id: \.self) { index in bar(index) }
        }
        .frame(height: 28)
        .animation(reduceMotion ? nil : Animation.easeOut(duration: 0.09), value: history)
        .onChange(of: level) { _, sample in update(sample) }
        .accessibilityHidden(true)
    }
}

/// This panel never takes focus or enables unaddressed commands.
struct ListeningDock: View {
    @ObservedObject var state: AssistantState
    let expand: () -> Void
    var body: some View {
        Button(action: expand) {
            HStack(spacing: 12) {
                SlipstreamMark().fill(lavender).frame(width: 19, height: 19)
                VoiceWave(level: state.inputLevel)
                Circle().fill(state.hearingWake ? Color.mint : Color.orange).frame(width: 6, height: 6)
            }
            .padding(.horizontal, 15).frame(height: 36)
            .background(Color.black.opacity(0.92), in: Capsule())
            .overlay(Capsule().strokeBorder(lavender.opacity(state.hearingWake ? 0.9 : 0.3)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Slipstream listening. Open assistant")
        .help(state.listeningStatus + " · Say Hey Slippy")
    }
}

private struct BubbleHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 106
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
struct BubbleView: View {
    @ObservedObject var state: AssistantState
    var onDismiss: () -> Void
    var onHeightChange: (CGFloat) -> Void
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:15) {
                BrandLogo(size:44,glow:true)
                    .scaleEffect(!reduceMotion && state.phase != "idle" ? 1.08 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration:0.4),value:state.phase)
                    .accessibilityHidden(true)
                Rectangle().fill(.primary.opacity(0.13)).frame(width:1,height:34)
                if state.phase == "idle" {
                    TextField("Ask Slipstream…",text:$state.prompt).textFieldStyle(.plain).font(.system(size:18)).focused($focused).onSubmit { state.submit() }
                } else {
                    Text(state.phase == "approval" ? "Confirm action" : (state.routingStatus.isEmpty ? "Thinking…" : state.routingStatus)).font(.system(size:18)).lineLimit(2).frame(maxWidth:.infinity,alignment:.leading)
                }
                if state.phase == "idle" {
                    Button { state.includeScreen.toggle() } label: { Image(systemName:state.includeScreen ? "macwindow.badge.plus" : "macwindow").font(.system(size:14)).foregroundStyle(state.includeScreen ? lavender : .secondary) }
                        .buttonStyle(.plain).help("Use the active window for spoken and typed requests").accessibilityLabel("Include front window").accessibilityValue(state.includeScreen ? "On" : "Off")
                }
                if !state.prompt.isEmpty && state.phase == "idle" {
                    Button { state.submit() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 28)).foregroundStyle(lavender)
                    }.buttonStyle(.plain).accessibilityLabel("Send")
                } else if state.phase == "thinking" {
                    Button("Cancel") { state.cancel() }.buttonStyle(.borderless)
                }
                Button(action:onDismiss) {
                    Image(systemName:"xmark").font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary)
                        .frame(width:24,height:32).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Dismiss Slipstream (Esc)").accessibilityLabel("Dismiss Slipstream")
            }.padding(.horizontal,16).frame(height:82)
            if state.activeListening {
                Divider().padding(.horizontal,20)
                VStack(alignment:.leading,spacing:6) {
                    HStack(spacing:8) {
                        if state.streamingWindow { Image(systemName:"macwindow").help("Window stream active") }
                        VoiceWave(level: state.inputLevel)
                        Text(state.listeningStatus.isEmpty ? "Active listening" : state.listeningStatus).font(.caption).foregroundStyle(.secondary)
                        Spacer()

                    }
                    if !state.activeTranscript.isEmpty {
                        Text(state.activeTranscript).font(.system(size:13)).lineLimit(3).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                    } else {
                        Text("Speak now. Use “Hey Slippy” when collapsed.").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal,18).padding(.vertical,8)
            }
            if !state.pendingSteps.isEmpty {
                Divider().padding(.horizontal,20)
                VStack(alignment:.leading,spacing:8) {
                    ScrollView {
                        Text(state.pendingSteps.map(\.summary).joined(separator:"\n"))
                            .font(.system(size:14)).frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(maxHeight:86)
                    HStack {
                        if state.activeListening { Text("Say confirm or cancel").font(.caption) }
                        Spacer()
                        Button("Cancel") { state.cancel() }
                        Button("Confirm") { state.confirm() }.buttonStyle(.borderedProminent).tint(lavender)
                    }
                }.padding(14)
            } else if let proposal = state.pending, let target = state.pendingTarget {
                Divider().padding(.horizontal,20)
                VStack(alignment:.leading,spacing:10) {
                    Text(proposal.action == .press ? "Press “\(target.label)”?" : "Replace text in “\(target.label)”?").font(.headline)
                    Text(proposal.text.isEmpty ? "The action will be sent to the target application." : proposal.text).font(.system(size:13)).lineLimit(5)
                    HStack { if state.activeListening { Text("Say confirm or cancel").font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("Cancel") { state.cancel() }; Button("Confirm") { state.confirm() }.buttonStyle(.borderedProminent).tint(lavender) }
                }.padding(18)
            } else if !state.response.isEmpty {
                Divider().padding(.horizontal,20)
                VStack(alignment:.leading,spacing:8) {
                    HStack { Spacer(); Button { state.response = "" } label:{ Image(systemName:"xmark").font(.system(size:11)) }.buttonStyle(.plain).help("Dismiss response") }
                    ScrollView { Text(state.response).font(.system(size:14)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:145)
                    HStack { Spacer(); Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(state.response,forType:.string) }.buttonStyle(.borderless) }
                }.padding(.horizontal,18).padding(.bottom,14)
            }
        }.fixedSize(horizontal:false,vertical:true)
          .glass(state.response.isEmpty && state.pending == nil ? 42 : 27,emphasis:true)
          .padding(12)
          .background { GeometryReader { geometry in Color.clear.preference(key:BubbleHeightKey.self,value:geometry.size.height) } }
          .onPreferenceChange(BubbleHeightKey.self) { height in DispatchQueue.main.async { onHeightChange(height) } }
          .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
          .onAppear { focused = true }
          .onChange(of:state.bubblePresentation) { _, _ in focused = true }
          .onChange(of:state.phase) { _, value in if value == "idle" { focused = true } }
          .onExitCommand(perform:onDismiss)
    }
}
