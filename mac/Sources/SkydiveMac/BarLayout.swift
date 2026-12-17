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

    /// The panel frame for content whose `fittingSize` includes a clear `margin` on every side
    /// (room for the glass's shadow). The visible glass, not the margin, sits `edgeInset` from the
    /// edge: the glass size goes through `frame`, and the result is outset by `margin`. Since the
    /// pinned edge depends only on `placement`, a taller fitting size grows the panel away from it.
    public static func panelFrame(fittingSize: CGSize, visibleFrame: CGRect, placement: BarPlacement,
                                  margin: CGFloat) -> CGRect {
        let glass = CGSize(width: max(0, fittingSize.width - 2 * margin),
                           height: max(0, fittingSize.height - 2 * margin))
        return frame(contentSize: glass, visibleFrame: visibleFrame, placement: placement)
            .insetBy(dx: -margin, dy: -margin)
    }

    /// Converts a global Quartz rect (top-left origin, as Accessibility reports window frames) to
    /// AppKit screen coordinates (bottom-left origin of the primary screen).
    public static func appKitRect(fromQuartz rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Index of the screen showing most of `windowFrame` (AppKit coordinates), else the one holding
    /// its center, else nil.
    public static func screenIndex(containing windowFrame: CGRect, screenFrames: [CGRect]) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (i, screen) in screenFrames.enumerated() {
            let overlap = screen.intersection(windowFrame)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > 0, area > (best?.area ?? 0) { best = (i, area) }
        }
        if let best { return best.index }
        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        return screenFrames.firstIndex { $0.contains(center) }
    }
}
#endif
