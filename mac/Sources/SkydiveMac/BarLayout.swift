// Where the floating HUD bar sits on a screen: centered horizontally in the visible frame (the
// area not covered by the menu bar or Dock), 16 pt from the bottom or top edge. Pure geometry,
// so it can be tested without a window. macOS only.
#if os(macOS)
import CoreGraphics

/// Which screen edge the bar is pinned to.
public enum BarPlacement: String, Sendable {
    case bottom, top
}

public enum BarLayout {
    /// Gap between the bar and the edge it is pinned to.
    public static let edgeInset: CGFloat = 16

    /// AppKit coordinates (bottom-left origin). Centered horizontally in `visibleFrame`;
    /// bottom: content's bottom edge `edgeInset` above `visibleFrame.minY`; top: top edge `edgeInset` below `visibleFrame.maxY`.
    public static func frame(contentSize: CGSize, visibleFrame: CGRect, placement: BarPlacement) -> CGRect {
        let x = (visibleFrame.minX + (visibleFrame.width - contentSize.width) / 2).rounded()
        let y: CGFloat
        switch placement {
        case .bottom:
            y = visibleFrame.minY + edgeInset
        case .top:
            y = visibleFrame.maxY - edgeInset - contentSize.height
        }
        return CGRect(x: x, y: y.rounded(), width: contentSize.width, height: contentSize.height)
    }

    /// The placement in effect: `.top` while `coveredByBar`, else the user's choice.
    public static func placement(preferred: BarPlacement, coveredByBar: Bool) -> BarPlacement {
        coveredByBar ? .top : preferred
    }
}
#endif
