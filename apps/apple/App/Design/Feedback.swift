// Toasts (with Undo) and the busy indicator: small, quiet confirmations that an
// optimistic action happened or that the host Mac is still working on a tap.
import SwiftUI
import UIKit

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var systemImage: String?
    var undo: (@MainActor () async -> Void)?

    static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
}

/// One toast at a time, app-wide. Hides itself after a few seconds.
@MainActor
@Observable
final class ToastCenter {
    static let shared = ToastCenter()

    private(set) var current: Toast?
    private var hideTask: Task<Void, Never>?

    func show(_ text: String, systemImage: String? = nil, undo: (@MainActor () async -> Void)? = nil) {
        let toast = Toast(text: text, systemImage: systemImage, undo: undo)
        current = toast
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(undo == nil ? 3 : 5))
            guard !Task.isCancelled, self?.current?.id == toast.id else { return }
            self?.current = nil
        }
    }

    func dismiss() {
        hideTask?.cancel()
        current = nil
    }
}

struct ToastOverlay: View {
    @State private var center = ToastCenter.shared

    var body: some View {
        Group {
            if let toast = center.current {
                HStack(spacing: 12) {
                    if let systemImage = toast.systemImage {
                        Image(systemName: systemImage)
                            .foregroundStyle(.secondary)
                    }
                    Text(toast.text)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                    if let undo = toast.undo {
                        Button("Undo") {
                            Haptics.tap()
                            center.dismiss()
                            Task { await undo() }
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Brand.accent)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect(.regular, in: Capsule())
                .padding(.horizontal, 20)
                .padding(.bottom, 76)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.id)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.spring(duration: 0.35), value: center.current)
    }
}

/// A spinner for work the owner is waiting on. It appears only after 300 ms
/// (fast replies never flash it) and then stays at least 600 ms.
@MainActor
@Observable
final class Busy {
    static let shared = Busy()

    static let showAfter: Duration = .milliseconds(300)
    static let minVisible: Duration = .milliseconds(600)

    private(set) var visible = false
    private var running = 0
    private var shownAt: ContinuousClock.Instant?
    private var showTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var window: UIWindow?

    /// Run `work` with the indicator armed.
    func track<T>(_ work: () async throws -> T) async rethrows -> T {
        start()
        defer { finish() }
        return try await work()
    }

    func start() {
        running += 1
        hideTask?.cancel()
        guard !visible, showTask == nil else { return }
        showTask = Task { [weak self] in
            try? await Task.sleep(for: Self.showAfter)
            guard let self, !Task.isCancelled, self.running > 0 else { return }
            self.visible = true
            self.shownAt = .now
            self.showTask = nil
        }
    }

    func finish() {
        running = max(0, running - 1)
        guard running == 0 else { return }
        showTask?.cancel()
        showTask = nil
        guard visible, let shownAt else { return }
        let remaining = Self.minVisible - (ContinuousClock.now - shownAt)
        hideTask = Task { [weak self] in
            if remaining > .zero { try? await Task.sleep(for: remaining) }
            guard let self, !Task.isCancelled, self.running == 0 else { return }
            self.visible = false
            self.shownAt = nil
        }
    }

    /// A window of its own above everything (sheets included) that never takes a touch.
    func install() {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let host = UIHostingController(rootView: BusyOverlay())
        host.view.backgroundColor = .clear
        let overlay = PassThroughWindow(windowScene: scene)
        overlay.windowLevel = .alert + 1
        overlay.rootViewController = host
        overlay.isUserInteractionEnabled = false
        overlay.isHidden = false
        window = overlay
    }
}

private final class PassThroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

private struct BusyOverlay: View {
    @State private var busy = Busy.shared

    var body: some View {
        VStack {
            if busy.visible {
                ProgressView()
                    .controlSize(.regular)
                    .tint(Brand.accent)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular, in: .circle)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                    .accessibilityLabel("Working")
            }
            Spacer()
        }
        .padding(.top, 58)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: busy.visible)
    }
}
