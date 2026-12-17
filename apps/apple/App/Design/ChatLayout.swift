import CoreGraphics
import SwiftUI
import UIKit

/// Shared measures, so a wider phone or an iPad keeps lines readable instead of
/// stretching them, and the same numbers are not re-typed in every view.
///
/// The measures are not fixed: they come from one scale chosen off the window's
/// width, so the compact phones get tighter cards and the wide layouts breathe.
enum ChatLayout {
    enum Scale { case compact, regular, wide }

    struct Metrics: Equatable {
        /// Widest the transcript column reads before it is centred in the window.
        var readableColumn: CGFloat
        /// Widest a media card, player or file row goes.
        var mediaCard: CGFloat
        /// Widest a small label column sitting beside an icon.
        var chipColumn: CGFloat
        /// Smallest side a primary tap control should have.
        var touchTarget: CGFloat
        /// Space a card or a control keeps from its neighbours.
        var gutter: CGFloat

        static func scale(for width: CGFloat) -> Scale {
            switch width {
            case ..<390: .compact
            case ..<760: .regular
            default: .wide
            }
        }

        init(scale: Scale) {
            switch scale {
            case .compact:
                readableColumn = 720; mediaCard = 300; chipColumn = 210; touchTarget = 44; gutter = 10
            case .regular:
                readableColumn = 760; mediaCard = 360; chipColumn = 260; touchTarget = 44; gutter = 12
            case .wide:
                readableColumn = 820; mediaCard = 420; chipColumn = 300; touchTarget = 48; gutter = 16
            }
        }
    }

    /// The scale for the width the window is laying out right now. Read fresh on
    /// each access, so a rotation or a split-view resize picks up the new one.
    static var metrics: Metrics { Metrics(scale: Metrics.scale(for: currentWidth)) }

    /// Widest the transcript column reads before it is centred in the window.
    static var readableColumn: CGFloat { metrics.readableColumn }
    /// Widest a media card, player or file row goes.
    static var mediaCard: CGFloat { metrics.mediaCard }
    /// Widest a small label column sitting beside an icon.
    static var chipColumn: CGFloat { metrics.chipColumn }
    /// Smallest side a primary tap control should have.
    static var touchTarget: CGFloat { metrics.touchTarget }
    /// Space a card or a control keeps from its neighbours.
    static var gutter: CGFloat { metrics.gutter }

    private static var currentWidth: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?
            .bounds.width ?? 393
    }
}

extension View {
    /// Guarantee a control reaches the touch target even when its glyph is small.
    func touchTarget(_ side: CGFloat? = nil) -> some View {
        frame(minWidth: side ?? ChatLayout.touchTarget, minHeight: side ?? ChatLayout.touchTarget)
    }
}
