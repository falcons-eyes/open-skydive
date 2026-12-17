// The floating bar's glass: Liquid Glass on macOS 26+, a material with a hairline edge and a soft
// shadow below that. Also the two pieces the bar's morph needs (a container and an id), so call
// sites never branch on the OS version.
#if os(macOS)
import SwiftUI

extension View {
    /// Glass behind this view, clipped to `shape`. `tint` colors the glass (confirm, error).
    @ViewBuilder
    func barGlass<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                        .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
                    if let tint { shape.fill(tint.opacity(0.18)) }
                    shape.stroke((tint ?? .white).opacity(tint == nil ? 0.3 : 0.55), lineWidth: 1)
                }
            }
        }
    }

    /// Ties this glass to `id` so the bar morphs between states: `glassEffectID` on macOS 26+,
    /// `matchedGeometryEffect` below. Off (no morph, plain crossfade) when `enabled` is false.
    @ViewBuilder
    func barMorphID(_ id: String, in namespace: Namespace.ID, enabled: Bool) -> some View {
        if !enabled {
            self
        } else if #available(macOS 26, *) {
            glassEffectID(id, in: namespace)
        } else {
            matchedGeometryEffect(id: id, in: namespace)
        }
    }
}

/// `GlassEffectContainer` on macOS 26+ (glass shapes inside it blend and morph); a plain wrapper below.
struct BarGlassContainer<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer { content }
        } else {
            content
        }
    }
}
#endif
