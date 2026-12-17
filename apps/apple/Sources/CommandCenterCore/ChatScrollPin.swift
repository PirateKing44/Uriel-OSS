import Foundation

/// Whether a chat transcript follows new content at its end. One rule for
/// Projects, Hermes and Grok Bots:
///
/// - The transcript opens pinned to the end and follows new rows and a
///   streaming reply while pinned.
/// - Only the user's own scrolling unpins: reaching the end re-pins, leaving it
///   while dragging (or still decelerating) unpins. An image loading, a fold
///   opening above the end, or the app's own animated scroll moves the content
///   without unpinning.
/// - Unpinned, nothing scrolls: not a new row, not a new token. A "jump to
///   latest" control shows instead, and tapping it (or sending) pins again.
/// - Every scroll to the end the user asks for (Send, "jump to latest", Ask
///   Again, a thread opening) goes through `requestEnd`: the transcript stops
///   any momentum, scrolls to the end and settles there. A request made while
///   a flick is still decelerating wins: the leftover momentum does not unpin
///   again; only a new drag does.
/// - Show more and Show less on a long message (`beginFold`) hold the reader's
///   place: nothing follows the end while the bubble changes size, and the
///   transcript is not anchored to its end (`holding`) until the reader is at
///   the end again (by scrolling, or because it is in view once the fold has
///   settled) or asks to go there.
public struct ChatScrollPin: Equatable, Sendable {
    /// How close to the end still counts as "at the end", in points.
    public static let defaultTolerance: Double = 80

    public private(set) var pinned = true
    public private(set) var atBottom = true
    /// A scroll to the end was requested and has not landed yet.
    public private(set) var jumping = false
    /// A long message was just unfolded or folded: keep the reader's place.
    public private(set) var holding = false
    /// The newest scroll to the end asked for; the transcript runs it
    /// (`ChatScroll.scrollToEnd`) whenever this changes.
    public private(set) var endRequest: EndRequest?

    public init() {}

    /// Why the transcript might scroll to its end.
    public enum Change: Equatable, Sendable {
        /// Rows were added, or a streaming reply grew.
        case content
        /// The user sent a message or tapped "jump to latest".
        case userRequest
    }

    /// One request to scroll to the end.
    public struct EndRequest: Equatable, Sendable {
        /// Counts up, so asking twice runs twice.
        public let serial: Int
        /// Animate the scroll ("jump to latest"); else jump straight there
        /// once new rows are laid out (Send, Ask Again, a thread opening).
        public let animated: Bool

        public init(serial: Int, animated: Bool) {
            self.serial = serial
            self.animated = animated
        }
    }

    /// What is moving the transcript (SwiftUI's `ScrollPhase`, without SwiftUI).
    public enum Motion: Equatable, Sendable {
        /// Still, or a finger is down but has not moved it yet (`.tracking`).
        case idle
        /// The user's finger is moving it (`.interacting`).
        case dragging
        /// Momentum after the user lifted the finger (`.decelerating`).
        case decelerating
        /// An animated scroll the app started (`.animating`).
        case programmatic
    }

    /// The visible bottom (offset plus height, less the bottom inset the
    /// composer takes) is within `tolerance` of the content's end.
    public static func isAtBottom(
        contentOffsetY: Double,
        containerHeight: Double,
        bottomInset: Double,
        contentHeight: Double,
        tolerance: Double = defaultTolerance
    ) -> Bool {
        contentOffsetY + containerHeight - bottomInset >= contentHeight - tolerance
    }

    /// Whether the actual end marker is visible. This is deliberately tighter
    /// than `isAtBottom`: being close enough to keep following a streaming
    /// reply is not enough evidence to hide the button that takes the reader
    /// to the latest line.
    public static func isAtEnd(
        contentOffsetY: Double,
        containerHeight: Double,
        bottomInset: Double,
        contentHeight: Double
    ) -> Bool {
        isAtBottom(
            contentOffsetY: contentOffsetY,
            containerHeight: containerHeight,
            bottomInset: bottomInset,
            contentHeight: contentHeight,
            tolerance: 2
        )
    }

    /// Whether leaving the end during `motion` is the user scrolling away.
    /// The app's own scroll never is; momentum is not while a jump is landing
    /// (it is what the jump's tap interrupted).
    private func unpins(_ motion: Motion) -> Bool {
        switch motion {
        case .dragging: true
        case .decelerating: !jumping
        case .idle, .programmatic: false
        }
    }

    /// The scroll geometry changed while the transcript moved by `motion`.
    public mutating func geometryChanged(atBottom: Bool, motion: Motion) {
        self.atBottom = atBottom
        if motion == .dragging { jumping = false }
        if atBottom {
            // A bubble changing size can bring the end into view; only the
            // reader's own scrolling there follows it again.
            guard !holding || scrolledByUser(motion) else { return }
            holding = false
            pinned = true
        } else if unpins(motion) {
            pinned = false
        }
    }

    private func scrolledByUser(_ motion: Motion) -> Bool {
        motion == .dragging || motion == .decelerating
    }

    /// Show more or Show less was tapped on a long message.
    public mutating func beginFold() {
        pinned = false
        jumping = false
        holding = true
    }

    /// The fold's animation is over and lazy rows have settled: with the end
    /// in view there is nothing left to hold, so follow it again.
    public mutating func foldSettled() {
        guard holding, atBottom else { return }
        holding = false
        pinned = true
    }

    /// The scroll phase changed. The geometry can report leaving the end just
    /// before the phase says the user is scrolling, so check again here. A new
    /// drag ends a jump: the user has taken over.
    public mutating func scrollPhaseChanged(motion: Motion) {
        if motion == .dragging { jumping = false }
        if unpins(motion), !atBottom { pinned = false }
        // Scrolling with the end already in view takes over from a held fold
        // (the geometry does not change, so nothing else would say so).
        if holding, atBottom, scrolledByUser(motion) {
            holding = false
            pinned = true
        }
    }

    /// Follow the end again without scrolling.
    public mutating func follow() {
        pinned = true
        holding = false
    }

    /// Scroll to the end (Send, Ask Again, a thread opening): follow it, and
    /// keep following while the scroll this interrupted winds down.
    public mutating func requestEnd(animated: Bool = false) {
        pinned = true
        holding = false
        jumping = true
        endRequest = EndRequest(serial: (endRequest?.serial ?? 0) &+ 1, animated: animated)
    }

    /// A send the user asked for at the tap has returned: go to the end once
    /// more, unless they unfolded a message to read meanwhile.
    public mutating func requestEndAfterSend() {
        guard pinned, !holding else { return }
        requestEnd()
    }

    /// The user tapped "jump to latest": an animated `requestEnd`.
    public mutating func jumpToLatest() {
        requestEnd(animated: true)
    }

    /// The jump's bounded layout passes have ended. A stale or incomplete
    /// landing becomes an ordinary unpinned state, so the button remains
    /// available instead of disappearing halfway through the transcript.
    public mutating func jumpLanded() {
        jumping = false
        if !atBottom { pinned = false }
    }

    /// Whether `change` scrolls the transcript to its end.
    public func shouldScroll(on change: Change) -> Bool {
        switch change {
        case .content: pinned
        case .userRequest: true
        }
    }

    /// Keep the jump control until an explicit scroll has really landed.
    public var showsJumpToLatest: Bool { !pinned || (jumping && !atBottom) }
}
