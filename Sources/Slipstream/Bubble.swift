import SwiftUI
import AppKit
import SlipstreamCore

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

/// Non-activating audio meter.
struct ListeningDock: View {
    @ObservedObject var state: AssistantState
    let expand: () -> Void
    var body: some View {
        Button(action: expand) {
            HStack(spacing: 12) {
                SlipstreamMark().fill(lavender).frame(width: 19, height: 19)
                VoiceWave(level: state.inputLevel)
            }
            .padding(.horizontal, 15).frame(height: 36)
            .background(Color.black.opacity(0.92), in: Capsule())
            .overlay(Capsule().strokeBorder(lavender.opacity(0.3)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Slipstream listening. Open assistant")
        .help(state.requireWakePhrase ? "Say Hey Slippy" : "Speak a request")
    }
}

private struct BubbleHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 52
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct BubbleView: View {
    @ObservedObject var state: AssistantState
    var onDismiss: () -> Void
    var onHeightChange: (CGFloat) -> Void
    @FocusState private var focused: Bool

    private var pill: some View {
        HStack(spacing: 10) {
            Button(action: onDismiss) {
                SlipstreamMark().fill(lavender).frame(width: 19, height: 19)
                    .frame(width: 24, height: 30).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Collapse (Esc)").accessibilityLabel("Collapse")
            if state.phase == "idle" {
                let hint = state.activeListening ? "Ask Slippy" : "Type a request"
                TextField(hint, text: Binding(get: { state.prompt }, set: { state.setPrompt($0) }))
                    .textFieldStyle(.plain).font(.system(size: 15))
                    .focused($focused).onSubmit { state.submitManual() }
            } else {
                Text(state.phase == "approval" ? "Review action" : (state.routingStatus.isEmpty ? "Working…" : state.routingStatus))
                    .font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            if state.streamingWindow {
                Image(systemName: "macwindow").font(.caption).foregroundStyle(lavender).help("Window streaming")
            }
            if state.phase == "thinking" {
                Button { state.cancel() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("Cancel task")
            } else if state.phase == "idle" &&
                (!BubbleSubmission.isEmpty(state.prompt) || !BubbleSubmission.isEmpty(state.activeTranscript)) {
                Button { state.submitManual() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 22)).foregroundStyle(lavender)
                }.buttonStyle(.plain).help("Submit request or transcription").accessibilityLabel("Submit")
            } else if state.activeListening && BubbleSubmission.isEmpty(state.prompt)
                && BubbleSubmission.isEmpty(state.activeTranscript) {
                VoiceWave(level: state.inputLevel)
                    .scaleEffect(0.72).frame(width: 48, height: 24)
                    .help(state.listeningStatus)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Color(white: 0.07), in: Capsule())
        .overlay(Capsule().strokeBorder(lavender.opacity(0.3)))
    }

    @ViewBuilder private var transcription: some View {
        if !BubbleSubmission.isEmpty(state.activeTranscript) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Transcription").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if state.activeListening, !state.listeningStatus.isEmpty {
                        Text(state.listeningStatus).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Text(state.activeTranscript)
                    .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8).padding(.horizontal, 12)
            .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    @ViewBuilder private var submissionMessage: some View {
        if !state.submissionError.isEmpty {
            Text(state.submissionError).font(.caption).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
        }
    }

    private var reviewText: String {
        let prefix = state.contextualRequest ? "Contextual request — review before acting.\n" : ""
        var message: String
        if !state.pendingSteps.isEmpty {
            message = prefix + state.pendingSteps.map(\.summary).joined(separator: "\n")
        } else if let visual = state.pendingVisualGame {
            let reason = visual.proposal.text.isEmpty ? "" : "\n\(visual.proposal.text)"
            message = prefix + "Click “\(visual.region.label)” in the game?" + reason
        } else if let action = state.pending, let target = state.pendingTarget {
            message = action.action == .press ? prefix + "Press “\(target.label)”?" :
                prefix + "Replace text in “\(target.label)”?\n\(action.text)"
        } else {
            return prefix
        }
        if !state.bookingDetails.isEmpty {
            message += "\n\nBooking details:\n" + state.bookingDetails.joined(separator: "\n")
        }
        return message
    }

    @ViewBuilder private var details: some View {
        if state.phase == "approval" || !state.response.isEmpty {
            let reviewing = state.phase == "approval"
            let message = reviewing ? reviewText : state.response
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .vertical) {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                    ScrollView { Text(message).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 136)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .font(.system(size: 13)).textSelection(.enabled)
                if reviewing {
                    HStack {
                        Spacer()
                        Button("Cancel") { state.cancel() }
                        Button("Confirm") { state.confirm() }.buttonStyle(.borderedProminent).tint(lavender)
                    }
                }
            }
            .frame(maxHeight: reviewing ? 186 : 144)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 11).padding(.horizontal, 15)
            .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 18))
        }
    }

    @ViewBuilder private var pointerStatus: some View {
        if let pointerLocation = state.pointerLocation {
            Text("Slippy pointer · \(pointerLocation)").font(.caption2).foregroundStyle(.secondary)
                .padding(.horizontal, 12)
        }
    }

    @ViewBuilder private var failureDetails: some View {
        if let diagnostic = state.diagnostic {
            VStack(alignment: .leading, spacing: 3) {
                Text("Failure details").font(.caption).fontWeight(.semibold)
                Text(diagnostic).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    var body: some View {
        VStack(spacing: 5) { pill; transcription; pointerStatus; details; failureDetails; submissionMessage }
            .environment(\.colorScheme, .dark)
            .fixedSize(horizontal: false, vertical: true)
            .padding(4)
            .background { GeometryReader { geo in Color.clear.preference(key: BubbleHeightKey.self, value: geo.size.height) } }
            .onPreferenceChange(BubbleHeightKey.self) { height in DispatchQueue.main.async { onHeightChange(height) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onAppear { focused = state.focusPromptOnPresentation }
            .onChange(of: state.bubblePresentation) { _, _ in focused = state.focusPromptOnPresentation }
            .onChange(of: state.focusPromptOnPresentation) { _, value in if value { focused = true } }
            .onChange(of: state.phase) { _, value in if value == "idle" { focused = state.focusPromptOnPresentation } }
            .onChange(of: focused) { _, value in if value { state.focusPromptOnPresentation = true } }
            .onChange(of: state.prompt) { _, _ in state.submissionError = "" }
            .onChange(of: state.activeTranscript) { _, _ in state.submissionError = "" }
            .onExitCommand(perform: onDismiss)
    }
}
