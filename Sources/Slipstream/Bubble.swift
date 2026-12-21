import SwiftUI
import AppKit

/// Explicit AppKit drag target; SwiftUI hosting views do not reliably pass
/// empty-background dragging through to a borderless panel.
private final class BubbleDragView: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override var mouseDownCanMoveWindow: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}
private struct BubbleDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { BubbleDragView() }
    func updateNSView(_ view: NSView, context: Context) {}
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
                    .overlay { BubbleDragHandle().help("Drag Slipstream") }
                Rectangle().fill(.primary.opacity(0.13)).frame(width:1,height:34)
                if state.phase == "idle" {
                    TextField("Ask Slipstream…",text:$state.prompt).textFieldStyle(.plain).font(.system(size:18)).focused($focused).onSubmit { state.submit() }
                } else {
                    Text(state.phase == "listening" ? (state.liveTranscript.isEmpty ? "Listening…" : state.liveTranscript) : state.phase == "transcribing" ? "Transcribing…" : state.phase == "approval" ? "Confirm action" : (state.routingStatus.isEmpty ? "Thinking…" : state.routingStatus)).font(.system(size:18)).lineLimit(2).frame(maxWidth:.infinity,alignment:.leading)
                }
                if state.phase == "idle" {
                    Button { state.includeScreen.toggle() } label: { Image(systemName:state.includeScreen ? "macwindow.badge.plus" : "macwindow").font(.system(size:14)).foregroundStyle(state.includeScreen ? lavender : .secondary) }
                        .buttonStyle(.plain).help("Include the previously active window in this request").accessibilityLabel("Include front window").accessibilityValue(state.includeScreen ? "On" : "Off")
                }
                Button {
                    if state.phase == "thinking" || state.phase == "transcribing" || state.phase == "approval" { state.cancel() }
                    else if !state.prompt.isEmpty && state.phase == "idle" { state.submit() }
                    else { state.toggleMic() }
                } label: {
                    Image(systemName:state.phase != "idle" || (state.activeListening && state.prompt.isEmpty) ? "stop.fill" : state.prompt.isEmpty ? "mic.fill" : "arrow.up")
                        .font(.system(size:17,weight:.medium)).frame(width:46,height:46).background(.primary.opacity(0.10),in:Circle())
                }.buttonStyle(.plain).accessibilityLabel(state.phase == "listening" ? "Stop and transcribe" : state.phase != "idle" ? "Cancel" : state.prompt.isEmpty ? (state.activeListening ? "Stop active listening" : "Start active listening") : "Submit")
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
                        Circle().fill(Color.red).frame(width:7,height:7)
                        Text(state.listeningStatus.isEmpty ? "Active listening" : state.listeningStatus).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Stop listening") { state.stopActiveListening() }.buttonStyle(.borderless).font(.caption)
                    }
                    if !state.activeTranscript.isEmpty {
                        Text(state.activeTranscript).font(.system(size:13)).lineLimit(3).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                    } else {
                        Text("Speak naturally. Say “Slipstream” when the window is hidden.").font(.caption).foregroundStyle(.secondary)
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
