// The scrolling transcript every chat surface uses: the rows in a readable
// column, an invisible end row, the pin to the end (`ChatScrollPin`) and the
// "jump to latest" button while unpinned. The caller wraps it in a
// `ScrollViewReader` and puts its composer in the bottom safe-area inset.
import CommandCenterCore
import SwiftUI
import UIKit

struct ChatTranscriptView<Rows: View, Empty: View>: View {
    let style: ChatSurfaceStyle
    @Binding var pin: ChatScrollPin
    let proxy: ScrollViewProxy
    /// Changes whenever rows are added or a streaming reply grows.
    let signature: Int
    /// The jump button shows only over a transcript that has rows.
    let hasContent: Bool
    @ViewBuilder var rows: () -> Rows
    /// Loading and empty states, centred over the transcript.
    @ViewBuilder var empty: () -> Empty

    @State private var phase: ScrollPhase = .idle
    @State private var endVisible = false
    /// The `UIScrollView` under the `ScrollView`, to stop a flick's momentum.
    @State private var scroller = ChatScroller()
    @State private var fold = ChatFoldAction()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: ChatScrollPin.Motion { ChatScroll.motion(phase) }

    var body: some View {
        ScrollView {
            // The invisible end marker must not add a message-sized gap
            // between the last row (often Working…) and the composer.
            VStack(spacing: 0) {
                LazyVStack(alignment: .leading, spacing: style.rowSpacing) {
                    rows()
                }
                Color.clear
                    .frame(height: 1)
                    .id(style.bottomID)
                    .onDisappear { endVisible = false }
                    .onScrollVisibilityChange(threshold: 0.5) { visible in
                        endVisible = visible
                        if visible {
                            pin.geometryChanged(atBottom: true, motion: .programmatic)
                            if pin.jumping { pin.jumpLanded() }
                        } else if phase == .interacting || phase == .decelerating {
                            pin.geometryChanged(atBottom: false, motion: motion)
                        }
                    }
            }
            .padding(.horizontal, style.horizontalPadding)
            .padding(.top, style.topPadding)
            .padding(.bottom, style.bottomPadding)
            .frame(maxWidth: style.column ?? .infinity)
            .frame(maxWidth: .infinity)
            .background { ScrollViewFinder(scroller: scroller) }
        }
        .modifier(BottomAnchor(shortContentAtBottom: style.shortContentAtBottom, holding: pin.holding))
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { _, newPhase in
            if newPhase == .interacting { scroller.jump?.cancel() }
            phase = newPhase
            pin.scrollPhaseChanged(motion: ChatScroll.motion(newPhase))
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            ChatScrollPin.isAtEnd(
                contentOffsetY: geometry.contentOffset.y,
                containerHeight: geometry.containerSize.height,
                bottomInset: geometry.contentInsets.bottom,
                contentHeight: max(0, geometry.contentSize.height - style.bottomPadding)
            )
        } action: { _, atBottom in
            // Only the user's own scrolling unpins: an image loading, a fold
            // opening above the end, or the jump's own animated scroll must not.
            pin.geometryChanged(atBottom: atBottom, motion: motion)
            // The bottom marker, rather than a timer, completes an explicit
            // jump. This keeps the control available until the visible end
            // has actually arrived above the composer.
            if atBottom, pin.jumping { pin.jumpLanded() }
            if !atBottom, pin.pinned, !pin.jumping, phase == .idle {
                ChatScroll.scrollToEnd(proxy, style: style, scroller: scroller, pin: $pin,
                                       animated: false, afterResize: true)
            }
        }
        // Keyboard and rotation resize the viewport without changing the
        // transcript signature. When the reader was following, replace any
        // stale layout task with the same end request. A reader who moved up
        // keeps their place.
        .onScrollGeometryChange(for: CGSize.self) {
            CGSize(width: $0.containerSize.width, height: $0.containerSize.height - $0.contentInsets.bottom)
        } action: { oldSize, newSize in
            guard oldSize != newSize, pin.pinned, !pin.jumping else { return }
            ChatScroll.scrollToEnd(proxy, style: style, scroller: scroller, pin: $pin,
                                   animated: false, afterResize: true)
        }
        // No scroll on every content-height change: in a lazy stack the height
        // keeps changing as rows replace estimates, and scrolling on each change
        // looped. The `.sizeChanges` anchor keeps the end in view instead.
        .onChange(of: signature) {
            guard !pin.jumping, pin.shouldScroll(on: .content) else { return }
            ChatScroll.scrollToEnd(
                proxy,
                style: style,
                scroller: scroller,
                pin: $pin,
                animated: false
            )
        }
        // Every scroll to the end the user asks for (Send, jump to latest, Ask
        // Again, a thread opening): `ChatScrollPin.requestEnd`.
        .onChange(of: pin.endRequest) { _, request in
            guard let request else { return }
            ChatScroll.scrollToEnd(
                proxy,
                style: style,
                scroller: scroller,
                pin: $pin,
                animated: request.animated && !reduceMotion
            )
        }
        .environment(\.chatFold, fold.performing { id, startHidden, toggle in
            ChatScroll.fold(proxy, id: id, startHidden: startHidden, pin: $pin, isIdle: { phase == .idle }, toggle: toggle)
        })
        .onDisappear { scroller.jump?.cancel(); endVisible = false }
        .overlay { empty() }
        // An overlay, not part of the bottom inset: growing the inset would
        // itself move the view off the end and keep the button showing.
        .overlay(alignment: .bottom) {
            ZStack {
                if pin.showsJumpToLatest, !endVisible, hasContent {
                    Button {
                        Haptics.tap()
                        pin.jumpToLatest()
                    } label: {
                        Image(systemName: "arrow.down").font(.body.weight(.semibold)).frame(width: 22, height: 22)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .padding(.bottom, 8)
                    .accessibilityLabel("Scroll to bottom")
                    .accessibilityIdentifier(style.jumpID)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            // On the button only: on the whole scroll view this implicit
            // animation also animated the scroll that changed the pin.
            .animation(.easeInOut(duration: 0.15), value: pin.pinned)
        }
    }
}

/// Open at the end and stay there as content grows. A short Projects chat sits
/// at the bottom; a short Hermes or Grok thread reads from the top. While a
/// long message unfolds or folds (`ChatScrollPin.holding`) nothing anchors the
/// end, so the bubble's start stays where it is.
private struct BottomAnchor: ViewModifier {
    let shortContentAtBottom: Bool
    let holding: Bool

    func body(content: Content) -> some View {
        if shortContentAtBottom {
            content
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(holding ? nil : .bottom, for: .sizeChanges)
        } else {
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(holding ? nil : .bottom, for: .sizeChanges)
        }
    }
}

/// Show more and Show less on a long bubble: keeps the bubble's start in place
/// while it changes size, so neither the text nor a reply arriving at that
/// moment carries the reader away. Every transcript provides one.
///
/// A plain reference, so handing it down again never redraws the bubbles.
@MainActor
final class ChatFoldAction {
    /// The row, whether the bubble's start is above what is on screen, and the change itself.
    typealias Perform = @MainActor (_ id: String, _ startHidden: Bool, _ toggle: @escaping @MainActor () -> Void) -> Void

    private(set) var perform: Perform = { _, _, toggle in toggle() }

    nonisolated init() {}

    func performing(_ perform: @escaping Perform) -> ChatFoldAction {
        self.perform = perform
        return self
    }
}

extension EnvironmentValues {
    @Entry var chatFold: ChatFoldAction?
}

enum ChatScroll {
    /// Stop following the end, change the bubble, and leave its start where it
    /// is. Show less far down a long message has its start above the screen;
    /// only then does the transcript scroll, to bring the start back.
    @MainActor
    static func fold(
        _ proxy: ScrollViewProxy,
        id: String,
        startHidden: Bool,
        pin: Binding<ChatScrollPin>,
        isIdle: @escaping @MainActor () -> Bool,
        toggle: @escaping @MainActor () -> Void
    ) {
        pin.wrappedValue.beginFold()
        withAnimation(.snappy) {
            toggle()
            if startHidden { proxy.scrollTo(id, anchor: .top) }
        }
        Task { @MainActor in
            // `.snappy` runs about half a second; then lazy rows have settled.
            try? await Task.sleep(for: .milliseconds(550))
            guard pin.wrappedValue.holding else { return }
            // Not while the reader is already scrolling somewhere else.
            if startHidden, isIdle() { proxy.scrollTo(id, anchor: .top) }
            pin.wrappedValue.foldSettled()
        }
    }

    /// SwiftUI's scroll phase as the pin's `Motion`.
    static func motion(_ phase: ScrollPhase) -> ChatScrollPin.Motion {
        switch phase {
        case .interacting: .dragging
        case .decelerating: .decelerating
        case .animating: .programmatic
        default: .idle
        }
    }

    /// A scroll to the end the user asked for (`ChatScrollPin.requestEnd`):
    /// stop whatever is still moving the list and scroll to the end. One
    /// cancellable path serves new rows, Send, "jump to latest", Ask Again
    /// and a thread opening. Geometry, rather than a delayed correction,
    /// decides whether the end actually landed.
    ///
    /// Build 31 lost taps that came while a flick was still decelerating: the
    /// momentum kept setting the offset and overrode `scrollTo`, the button
    /// hid (the pin said "following") and the list stopped short of the end.
    /// Stopping the momentum first, as a finger on the list would, makes every
    /// tap land. The task yields through SwiftUI's layout passes and is
    /// replaced by any new content, keyboard resize, drag, or end request.
    @MainActor
    static func scrollToEnd(
        _ proxy: ScrollViewProxy,
        style: ChatSurfaceStyle,
        scroller: ChatScroller,
        pin: Binding<ChatScrollPin>,
        animated: Bool,
        afterResize: Bool = false
    ) {
        if !afterResize { scroller.stopMomentum() }
        let bottomID = style.bottomID
        scroller.jump?.cancel()
        scroller.jump = Task { @MainActor in
            // Only correct a measured gap. Keep a single task while estimates
            // settle and never interrupt the animation with an immediate snap.
            if afterResize {
                // Keyboard animations can report a new inset every frame.
                // Let the built-in anchor lay out the lazy stack first. A
                // drag, explicit jump, or newer resize cancels this check.
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
                guard !pin.wrappedValue.jumping else { return }
                if let view = scroller.scrollView, view.window != nil {
                    let end = view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height
                    if end - view.contentOffset.y <= style.bottomPadding + 2 { return }
                } else if pin.wrappedValue.atBottom {
                    return
                }
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled, pin.wrappedValue.pinned, !scroller.isTouched else { return }
            if animated {
                withAnimation(.easeOut(duration: 0.24)) { proxy.scrollTo(bottomID, anchor: .bottom) }
                try? await Task.sleep(for: .milliseconds(250))
            } else {
                proxy.scrollTo(bottomID, anchor: .bottom)
            }
            for pass in 0...3 {
                try? await Task.sleep(for: .milliseconds(32 << pass))
                guard !Task.isCancelled, pin.wrappedValue.pinned, !scroller.isTouched else { return }
                if let view = scroller.scrollView, view.window != nil {
                    let end = view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height
                    if end - view.contentOffset.y <= style.bottomPadding + 2 {
                        pin.wrappedValue.geometryChanged(atBottom: true, motion: .programmatic)
                        if pin.wrappedValue.jumping { pin.wrappedValue.jumpLanded() }
                        return
                    }
                    if pass >= 2 {
                        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: end), animated: false)
                    } else {
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                } else if !pin.wrappedValue.atBottom {
                    proxy.scrollTo(bottomID, anchor: .bottom)
                }
            }
            guard !Task.isCancelled else { return }
            if pin.wrappedValue.jumping {
                // The final UIKit correction may finish before SwiftUI has
                // delivered its next geometry callback.
                if let view = scroller.scrollView,
                   view.contentOffset.y + view.bounds.height - view.adjustedContentInset.bottom >= view.contentSize.height - style.bottomPadding - 2 {
                    pin.wrappedValue.geometryChanged(atBottom: true, motion: .programmatic)
                }
                pin.wrappedValue.jumpLanded()
            }
        }
    }
}

/// The `UIScrollView` behind a SwiftUI `ScrollView`, found by
/// `ScrollViewFinder`. SwiftUI has no call that stops momentum.
@MainActor
final class ChatScroller {
    weak var scrollView: UIScrollView?
    /// The jump's settle passes, replaced by the next tap.
    var jump: Task<Void, Never>?

    /// A finger is on the list.
    var isTouched: Bool { scrollView.map { $0.isTracking || $0.isDragging } ?? false }

    /// Stop a deceleration or bounce where it is. Setting the current offset
    /// without animation is UIKit's way to cancel momentum.
    func stopMomentum() {
        guard let scrollView, scrollView.isDecelerating else { return }
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
    }
}

/// An empty view in the scroll content that hands its enclosing
/// `UIScrollView` to a `ChatScroller`.
private struct ScrollViewFinder: UIViewRepresentable {
    let scroller: ChatScroller

    func makeUIView(context: Context) -> FinderView {
        let view = FinderView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.scroller = scroller
        return view
    }

    func updateUIView(_ view: FinderView, context: Context) {
        view.scroller = scroller
        view.attach()
    }

    final class FinderView: UIView {
        weak var scroller: ChatScroller?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        func attach() {
            guard let scroller, scroller.scrollView == nil || scroller.scrollView?.window == nil else { return }
            var view = superview
            while let current = view {
                if let scrollView = current as? UIScrollView {
                    scroller.scrollView = scrollView
                    return
                }
                view = current.superview
            }
        }
    }
}
