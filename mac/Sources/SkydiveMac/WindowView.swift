// The agent's view of a window it cannot read: apps such as Blender, games or design tools draw
// their controls themselves, so their accessibility tree is almost empty. When observation finds
// too few elements to act on, it attaches an image of the target window, and the model points
// into that image (`click_at`, `move_to`, `drag`) with x, y from 0 to 1000 across its width and
// height. `WindowView` holds the rules (when to attach, how big, how a point maps back to the
// screen) and the capture itself.
#if os(macOS)
import AppKit
import CoreText
import CoreGraphics
import Foundation
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif

public enum WindowView {
    /// Attach the window image when observation found fewer pointable elements than this.
    public static let sparseLimit = 6
    /// Longest side of the image sent to the model, in pixels.
    public static let maxSide = 1920
    public static let jpegQuality = 0.7

    /// Roles a model can point at by id. Windows, sheets, rows and cells are containers: an app
    /// that exposes only those (Blender shows just its window) still needs the image.
    static let pointableRoles: Set<String> = [
        "button", "textfield", "textarea", "checkbox", "radiobutton", "popupbutton", "menubutton",
        "combobox", "link", "menuitem", "slider", "tab", "searchfield", "incrementor", "disclosuretriangle",
    ]

    /// Whether an observation with these element roles needs the window image.
    public static func wantsImage(roles: [String]) -> Bool {
        roles.filter { pointableRoles.contains($0) }.count < sparseLimit
    }

    /// Whether a role is a control the model must click by id rather than by coordinates.
    public static func isPointable(role: String) -> Bool { pointableRoles.contains(role) }

    /// The screen point (global, top-left origin) for image coordinates `x`, `y` (0…1000) in a
    /// view of `frame`. Nil outside 0…1000 or for an empty frame. Kept a point inside the frame.
    public static func point(x: Double, y: Double, in frame: CGRect) -> CGPoint? {
        guard (0...1000).contains(x), (0...1000).contains(y), frame.width >= 1, frame.height >= 1 else { return nil }
        let px = frame.minX + x / 1000 * frame.width
        let py = frame.minY + y / 1000 * frame.height
        return CGPoint(x: min(max(px, frame.minX), frame.maxX - 1), y: min(max(py, frame.minY), frame.maxY - 1))
    }

    /// Pixel size of the image for a frame of `frame` points: the display's own pixels
    /// (`pixelsPerPoint`), scaled down so the longest side is at most `maxSide`.
    public static func imageSize(for frame: CGRect, pixelsPerPoint: Double) -> (width: Int, height: Int) {
        let w = Double(frame.width) * pixelsPerPoint, h = Double(frame.height) * pixelsPerPoint
        let scale = min(1, Double(maxSide) / max(w, h, 1))
        return (max(1, Int((w * scale).rounded())), max(1, Int((h * scale).rounded())))
    }

    /// The part of `frame` on the display that holds most of it, with that display's id and
    /// bounds (global points, top-left origin). Nil when it is on no display.
    static func displayPart(of frame: CGRect) -> (id: CGDirectDisplayID, bounds: CGRect, visible: CGRect)? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }
        var best: (CGDirectDisplayID, CGRect, CGRect, CGFloat)?
        for id in ids {
            let bounds = CGDisplayBounds(id)
            let part = bounds.intersection(frame)
            guard !part.isNull, part.width >= 1, part.height >= 1 else { continue }
            let area = part.width * part.height
            if best == nil || area > best!.3 { best = (id, bounds, part, area) }
        }
        return best.map { ($0.0, $0.1, $0.2) }
    }

    /// JPEG (base64) of what is on screen inside `frame` (global points, top-left origin), with
    /// this app's own windows (the bar, the agent cursor) left out, and the frame the image
    /// shows (the part of `frame` on its display). Needs Screen Recording and macOS 14.
    /// Grid lines every `gridStep` units of the 0–1000 space, labeled on the top and left edges,
    /// so the model can read positions off the image instead of estimating them: without it, its
    /// clicks on Blender's 17-unit-tall number fields landed about 10 units too high or low.
    static let gridStep = 100

    /// The grid positions (in pixels from the top-left) for an image `length` pixels long.
    static func gridLines(length: Int) -> [(units: Int, pixel: CGFloat)] {
        stride(from: gridStep, to: 1000, by: gridStep).map { ($0, CGFloat(length) * CGFloat($0) / 1000) }
    }

    /// `image` with the coordinate grid drawn over it.
    static func withGrid(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // CGContext's origin is bottom-left; the grid is measured from the top.
        ctx.setLineWidth(1)
        ctx.setStrokeColor(CGColor(red: 1, green: 0.2, blue: 0.8, alpha: 0.45))
        for (_, x) in gridLines(length: w) {
            ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: CGFloat(h)))
        }
        for (_, y) in gridLines(length: h) {
            ctx.move(to: CGPoint(x: 0, y: CGFloat(h) - y)); ctx.addLine(to: CGPoint(x: CGFloat(w), y: CGFloat(h) - y))
        }
        ctx.strokePath()
        // Fainter unlabeled lines halfway between, for small controls (Blender's fields are ~17 units).
        ctx.setStrokeColor(CGColor(red: 1, green: 0.2, blue: 0.8, alpha: 0.2))
        for (_, x) in gridLines(length: w) {
            let m = x - CGFloat(w) * CGFloat(gridStep) / 2000
            ctx.move(to: CGPoint(x: m, y: 0)); ctx.addLine(to: CGPoint(x: m, y: CGFloat(h)))
        }
        for (_, y) in gridLines(length: h) {
            let m = CGFloat(h) - (y - CGFloat(h) * CGFloat(gridStep) / 2000)
            ctx.move(to: CGPoint(x: 0, y: m)); ctx.addLine(to: CGPoint(x: CGFloat(w), y: m))
        }
        ctx.strokePath()
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, 11, nil)
        func label(_ text: String, at p: CGPoint) {
            let attr = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
            ])
            let line = CTLineCreateWithAttributedString(attr)
            let b = CTLineGetBoundsWithOptions(line, [])
            ctx.setFillColor(CGColor(red: 0.6, green: 0, blue: 0.45, alpha: 0.85))
            ctx.fill(CGRect(x: p.x - 1, y: p.y - 2, width: b.width + 3, height: b.height + 3))
            ctx.textPosition = CGPoint(x: p.x, y: p.y + 1)
            CTLineDraw(line, ctx)
        }
        for (u, x) in gridLines(length: w) { label("\(u)", at: CGPoint(x: x + 2, y: CGFloat(h) - 14)) }
        for (u, y) in gridLines(length: h) { label("\(u)", at: CGPoint(x: 2, y: CGFloat(h) - y + 2)) }
        return ctx.makeImage()
    }

    static func capture(frame: CGRect, pid: pid_t) async -> (jpegB64: String, frame: CGRect)? {
        #if canImport(ScreenCaptureKit)
        guard #available(macOS 14.0, *), let part = displayPart(of: frame) else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == part.id }) else { return nil }
            // Only the target app's windows (its menus and popups included): another app's
            // window over that region must not be sent to the model.
            guard let target = content.applications.first(where: { $0.processID == pid }) else { return nil }
            let filter = SCContentFilter(display: display, including: [target], exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = part.visible.offsetBy(dx: -part.bounds.minX, dy: -part.bounds.minY)
            let ppp = Double(CGDisplayPixelsWide(part.id)) / max(1, Double(part.bounds.width))
            let size = imageSize(for: part.visible, pixelsPerPoint: ppp)
            cfg.width = size.width
            cfg.height = size.height
            cfg.showsCursor = false
            let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            let rep = NSBitmapImageRep(cgImage: withGrid(shot) ?? shot)
            guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: jpegQuality]) else { return nil }
            return (jpeg.base64EncodedString(), part.visible)
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }
}
#endif
