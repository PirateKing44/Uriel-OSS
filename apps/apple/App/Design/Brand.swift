// Uriel V3 uses system surfaces and ink for everyday controls. The catalog
// accent remains reserved for a selected state, a deliberate callout, and the
// product mark, so a normal chat does not inherit the old bronze treatment.
import CommandCenterCore
import SwiftUI
import UIKit

enum Brand {
    /// Bronze #A0600F in light, gold #E6B04B in dark.
    static let accent = Color("AccentColor")
    /// Text and symbols drawn on the accent (white in light, near-black in dark).
    static let onAccent = Color("OnAccent")
    /// The normal V3 foreground. Keep menus, Send and everyday controls neutral.
    static let ink = Color.primary
    /// Adaptive page and raised surfaces. These deliberately follow appearance
    /// and accessibility contrast instead of hard-coding a light gray.
    static let paper = Color(uiColor: .systemBackground)
    static let soft = Color(uiColor: .secondarySystemBackground)
    static let softer = Color(uiColor: .tertiarySystemFill)
    static let name = ProductBranding.productName
}

@MainActor
enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func select() { UISelectionFeedbackGenerator().selectionChanged() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warn() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    /// A heavier knock — a call opening, a mode change worth feeling.
    static func thud() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }

    /// A chat event's haptic, the same on Projects, Hermes and Grok Bots
    /// (`ChatFeedback` in CommandCenterCore names which of the five above).
    static func play(_ event: ChatFeedback.Event) {
        switch ChatFeedback.kind(for: event) {
        case .tap: tap()
        case .select: select()
        case .success: success()
        case .warn: warn()
        case .thud: thud()
        }
    }
}

/// Rows highlight while pressed, as table cells do.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.08 : 0))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -6)
            )
    }
}

struct UrielMark: View {
    var size: CGFloat = 36

    var body: some View {
        Image("UrielMark")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The Uriel logo as the app icon draws it: the cream arch and gold bar on a
/// black rounded square. A hairline keeps its edge visible on a dark background.
struct UrielBadge: View {
    var size: CGFloat = 32

    var body: some View {
        Image("UrielBadge")
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

/// The badge with the product name, for launch, host setup and sign-in.
struct UrielLockup: View {
    var subtitle: String?

    var body: some View {
        VStack(spacing: 14) {
            UrielBadge(size: 84)
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
            VStack(spacing: 4) {
                Text(Brand.name)
                    .font(.largeTitle.bold())
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The agent's logo (Claude Code, Codex, …) or a neutral symbol.
struct AgentMark: View {
    let icon: ConversationAgentIcon?
    var fallbackLabel = "Agent"
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let icon {
                Image(icon.assetName)
                    .renderingMode(icon.usesTemplateRendering ? .template : .original)
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.16)
                    .accessibilityLabel(icon.displayName)
            } else {
                Image(systemName: "cpu")
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(fallbackLabel)
            }
        }
        .frame(width: size, height: size)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

enum RelativeTime {
    /// "9:41 AM" today, "Yesterday", "Tue" this week, "Oct 8" this year, "Oct 8, 25" before.
    static func short(_ milliseconds: Int64, now: Date = .now) -> String {
        guard milliseconds > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7, days >= 0 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year(.twoDigits))
    }
}
