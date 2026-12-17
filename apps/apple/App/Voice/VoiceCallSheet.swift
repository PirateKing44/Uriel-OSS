// The call screen: who you are talking to, whether they are listening or
// talking back, what was said, and the three things you can do — mute yourself,
// mute them, or hang up. Tap the ring to interrupt.
import CommandCenterCore
import SwiftUI

struct VoiceCallSheet: View {
    let title: String
    let subtitle: String
    /// Send a spoken turn and resolve with the agent's answer.
    let onTurn: (String) async -> String?
    let onEnd: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var call = VoiceCall()

    var body: some View {
        ZStack {
            LinearGradient(colors: [Brand.accent.opacity(0.22), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                Spacer(minLength: 8)
                header
                Spacer(minLength: 4)
                if call.showsTranscript { transcript }
                Spacer(minLength: 4)
                transcriptToggle
                controls
                Spacer(minLength: 12)
            }
            .padding(.horizontal, 24)
        }
        .overlay { if call.needsConsent { consentCard } }
        .preferredColorScheme(.dark)
        .task {
            call.onTurn = { text in
                Task {
                    let reply = await onTurn(text)
                    call.accept(reply: reply ?? "")
                }
            }
            call.onEnd = onEnd
            call.start()
        }
        .onDisappear { call.end() }
        .accessibilityIdentifier("conversation.call")
    }

    private var consentCard: some View {
        VStack(spacing: 14) {
            Text(VoicePrivacy.consentTitle).font(.headline)
            Text(VoicePrivacy.consentMessage)
                .font(.subheadline)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Cancel") { call.end(); dismiss() }
                    .buttonStyle(.glass)
                Button("Continue") { call.grantConsent() }
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(24)
        .accessibilityIdentifier("conversation.call.consent")
    }

    private var header: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(.white.opacity(0.08))
                    .frame(width: 132, height: 132)
                Circle()
                    .stroke(Brand.accent.opacity(call.phase == .listening ? 0.9 : 0.3), lineWidth: 2)
                    .frame(width: 132, height: 132)
                Text(subtitle.isEmpty ? String(title.prefix(1)) : String(subtitle.prefix(2)))
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
            }
            .scaleEffect(call.phase == .speaking ? 1.04 : 1)
            .animation(.easeInOut(duration: 0.35), value: call.phase)
            .contentShape(Circle())
            .onTapGesture { call.bargeIn() }
            .accessibilityLabel("Interrupt")

            Text(title).font(.title2.weight(.semibold))
            Text(call.muteSelf ? "Muted" : call.phase.word)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())

            if let problem = call.problem {
                Text(problem).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(call.history.enumerated()), id: \.offset) { _, turn in
                        Text(turn.you)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .foregroundStyle(.secondary)
                        if let them = turn.them {
                            Text(them)
                                .font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if !call.heard.isEmpty {
                        Text(call.heard)
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .id("live")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 240)
            .onChange(of: call.heard) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private var transcriptToggle: some View {
        Button {
            Haptics.select()
            call.showsTranscript.toggle()
        } label: {
            Label(
                call.showsTranscript ? "Hide transcript" : "Show transcript",
                systemImage: call.showsTranscript ? "captions.bubble.fill" : "captions.bubble"
            )
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("conversation.call.transcriptToggle")
    }

    private var controls: some View {
        HStack(spacing: 30) {
            callButton(
                symbol: call.muteSelf ? "mic.slash.fill" : "mic.fill",
                label: call.muteSelf ? "Unmute" : "Mute",
                on: call.muteSelf
            ) { call.setMuted(!call.muteSelf); Haptics.tap() }

            Button {
                Haptics.thud()
                call.end()
                dismiss()
            } label: {
                Image(systemName: "phone.down.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 68)
                    .background(.red, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End call")

            callButton(
                symbol: call.muteAgent ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: call.muteAgent ? "Unmute agent" : "Mute agent",
                on: call.muteAgent
            ) { call.muteAgent.toggle(); Haptics.tap() }
        }
        .overlay(alignment: .top) { waveform.offset(y: -46) }
    }

    private func callButton(symbol: String, label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(on ? .white : .primary)
                .frame(width: 54, height: 54)
                .background(on ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.white.opacity(0.14)), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var waveform: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { index in
                Capsule()
                    .fill(.white.opacity(0.7))
                    .frame(width: 3, height: barHeight(index))
            }
        }
        .opacity(call.phase == .speaking ? 0.35 : 1)
        .animation(.easeOut(duration: 0.12), value: call.level)
        .accessibilityHidden(true)
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let shape: [CGFloat] = [0.5, 0.85, 1, 0.75, 0.55]
        let base: CGFloat = 6
        return base + CGFloat(call.level) * 22 * shape[index]
    }
}
