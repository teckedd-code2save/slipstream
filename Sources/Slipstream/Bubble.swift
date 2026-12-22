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
    private var header: some View {
        HStack(spacing: 10) {
            SlipstreamMark().fill(lavender).frame(width: 22, height: 22)
            Text("Slipstream").font(.system(size: 14, weight: .semibold))
            Spacer()
            if state.activeListening {
                VoiceWave(level: state.inputLevel)
                    .help(state.listeningStatus)
                Text(state.hearingWake ? "Heard you" : "Listening").font(.caption).foregroundStyle(lavender)
            }
            Button(action: onDismiss) {
                Image(systemName: "chevron.up").font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 26).background(.white.opacity(0.09), in: Circle())
            }.buttonStyle(.plain).help("Collapse (Esc)").accessibilityLabel("Collapse Slipstream")
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            if state.phase == "idle" {
                TextField(state.activeListening ? "Speak or type a request" : "Type a request", text: $state.prompt)
                    .textFieldStyle(.plain).font(.system(size: 16)).focused($focused)
                    .onSubmit { state.submit() }
                Button { state.includeScreen.toggle() } label: {
                    Image(systemName: state.includeScreen ? "macwindow.badge.plus" : "macwindow")
                        .foregroundStyle(state.includeScreen ? lavender : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(state.streamingWindow ? "Window stream active" : "Include front window")
                .accessibilityLabel("Include front window").accessibilityValue(state.includeScreen ? "On" : "Off")
                if !state.prompt.isEmpty {
                    Button { state.submit() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 24)).foregroundStyle(lavender)
                    }.buttonStyle(.plain).accessibilityLabel("Send")
                }
            } else {
                Text(state.phase == "approval" ? "Review action" : (state.routingStatus.isEmpty ? "Thinking…" : state.routingStatus))
                    .lineLimit(2)
                Spacer()
                if state.phase == "thinking" {
                    Button("Cancel") { state.cancel() }.buttonStyle(.borderless)
                }
            }
        }
        .padding(.horizontal, 13).frame(minHeight: 40)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                header
                if state.activeListening && !state.activeTranscript.isEmpty {
                    Text(state.activeTranscript).font(.system(size: 16, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(3).truncationMode(.head).textSelection(.enabled)
                }
                composer
            }
            .padding(14)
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
          .background(Color(red: 0.065, green: 0.065, blue: 0.09).opacity(0.98), in: RoundedRectangle(cornerRadius: 23, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous).strokeBorder(lavender.opacity(0.28)))
          .environment(\.colorScheme, .dark)
          .padding(4)
          .background { GeometryReader { geometry in Color.clear.preference(key:BubbleHeightKey.self,value:geometry.size.height) } }
          .onPreferenceChange(BubbleHeightKey.self) { height in DispatchQueue.main.async { onHeightChange(height) } }
          .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
          .onAppear { focused = true }
          .onChange(of:state.bubblePresentation) { _, _ in focused = true }
          .onChange(of:state.phase) { _, value in if value == "idle" { focused = true } }
          .onExitCommand(perform:onDismiss)
    }
}
