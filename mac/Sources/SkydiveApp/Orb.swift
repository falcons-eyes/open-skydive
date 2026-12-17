// The bar's orb: a conic purple → cyan → pink gradient with a soft glow. It turns slowly while the
// agent acts, breathes with the microphone level while listening, and takes a state color
// otherwise. Reduce Motion: no turning, no breathing.
#if os(macOS)
import SwiftUI
import SkydiveKit

struct Orb: View {
    let phase: BarPhase
    /// Microphone level, 0…1.
    let level: Float
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Seconds per full turn while acting.
    private static let turnSeconds: Double = 6
    /// CSS `conic-gradient(from 200deg, …)` in SwiftUI's angle space (0° = 3 o'clock).
    private static let startAngle: Double = 110

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !rotates)) { context in
            Circle().fill(AngularGradient(colors: palette.colors, center: .center,
                                          angle: .degrees(Self.startAngle + spin(at: context.date))))
        }
        .frame(width: size, height: size)
        .saturation(dimmed ? 0.2 : 1)
        .opacity(dimmed ? 0.85 : 1)
        .overlay {
            if phase == .listening {
                Circle().stroke(.white.opacity(0.6), lineWidth: 1).blur(radius: 1.5).padding(1)
            }
        }
        .shadow(color: palette.glow.opacity(dimmed ? 0.45 : 0.9), radius: phase == .listening ? 11 : 7)
        .scaleEffect(scale)
        .animation(breathes ? .easeOut(duration: 0.1) : nil, value: level)
        .animation(.easeInOut(duration: 0.3), value: phase)
        .accessibilityHidden(true)
    }

    private var rotates: Bool { phase == .acting && !reduceMotion }
    private var breathes: Bool { phase == .listening && !reduceMotion }
    private var dimmed: Bool { phase == .idle || phase == .paused }

    private var scale: CGFloat {
        guard breathes else { return 1 }
        return 1 + CGFloat(min(max(level, 0), 1)) * 0.25
    }

    private func spin(at date: Date) -> Double {
        guard rotates else { return 0 }
        return date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.turnSeconds)
            / Self.turnSeconds * 360
    }

    private struct Palette {
        let colors: [Color]
        let glow: Color
    }

    private var palette: Palette {
        switch phase {
        case .idle, .paused:
            return Palette(colors: [.orbPurple, .orbCyan, .orbPink, .orbPurple], glow: .gray)
        case .acting:
            return Palette(colors: [.orbPurple, .orbCyan, .orbPink, .orbPurple], glow: .orbPurple)
        case .listening:
            return Palette(colors: [.orbPurple, .orbCyan, .orbPink, .orbPurple], glow: .orbCyan)
        case .confirm:
            return Palette(colors: [.orbAmber, .orbPink, .orbAmber], glow: .orbAmber)
        case .done(ok: true):
            return Palette(colors: [.orbGreen, .orbCyan, .orbGreen], glow: .orbGreen)
        case .done(ok: false), .error:
            return Palette(colors: [.orbOrange, .orbAmber, .orbOrange], glow: .orbOrange)
        }
    }
}

extension Color {
    /// `0xRRGGBB`.
    init(barHex hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255,
                  green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255)
    }

    static let orbPurple = Color(barHex: 0x8b5cf6)
    static let orbCyan = Color(barHex: 0x38bdf8)
    static let orbPink = Color(barHex: 0xf472b6)
    static let orbAmber = Color(barHex: 0xf59e0b)
    static let orbGreen = Color(barHex: 0x34d399)
    static let orbOrange = Color(barHex: 0xf97316)
}
#endif
