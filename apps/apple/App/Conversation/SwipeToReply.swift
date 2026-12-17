// Swipe a message to the right to reply to it, the way Messages does. Kept on
// the row (not the list) and simultaneous, so vertical scrolling still works and
// the drag only arms once it is clearly horizontal.
import SwiftUI
import UIKit

extension View {
    /// Swipe right past the threshold to run `action`. Fires a light haptic the
    /// moment the swipe arms and a success haptic when it commits.
    func swipeToReply(enabled: Bool = true, action: @escaping () -> Void) -> some View {
        modifier(SwipeToReply(enabled: enabled, action: action))
    }
}

private struct SwipeToReply: ViewModifier {
    var enabled: Bool
    var action: () -> Void

    @State private var armed = false

    private let threshold: CGFloat = 56

    func body(content: Content) -> some View {
        content
            .offset(x: armed ? 8 : 0)
            .animation(.snappy(duration: 0.15), value: armed)
            .gesture(ReplyPan { translation, state in
                let inRange = enabled && translation.x > threshold && abs(translation.y) < 50
                switch state {
                case .began, .changed:
                    guard inRange != armed else { return }
                    armed = inRange
                    if armed { Haptics.tap() }
                case .ended:
                    let committed = armed && inRange
                    armed = false
                    if committed {
                        Haptics.success()
                        action()
                    }
                default:
                    armed = false
                }
            })
    }
}

/// Reject vertical drags before recognition. Filtering only in onChanged
/// lets the row claim a flick before its parent scroll view can begin.
private struct ReplyPan: UIGestureRecognizerRepresentable {
    let update: (CGPoint, UIGestureRecognizer.State) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: pan.view)
            return speed.x > abs(speed.y) * 1.5
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        update(pan.translation(in: pan.view), pan.state)
    }
}
