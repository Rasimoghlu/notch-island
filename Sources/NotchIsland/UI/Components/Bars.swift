import SwiftUI
import NotchIslandCore

/// Thick capsule with a liquid fill: a lighter wave slides sideways in a 3 s linear loop.
/// The fill level animates when the value changes. The wave runs only while this view is
/// on screen (the expanded panel) and loops are enabled.
struct LiquidBar: View {
    var fraction: Double
    var color: Color = Theme.amber
    var highlight: Color = Theme.amberLight
    var height: CGFloat = 22
    @Environment(\.loopsEnabled) private var loops

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width * min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.border)
                ZStack {
                    Rectangle().fill(color)
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !loops)) { ctx in
                        let t = ctx.date.timeIntervalSinceReferenceDate
                        let phase = loops ? (t.truncatingRemainder(dividingBy: 3) / 3) : 0.25
                        Wave(phase: phase, amplitude: height * 0.16, baseline: 0.42)
                            .fill(highlight)
                    }
                }
                .frame(width: w)
                .clipShape(Capsule())
                .animation(.spring(response: 0.6, dampingFraction: 0.85), value: fraction)
            }
        }
        .frame(height: height)
    }
}

/// Fills everything below a sine line; `phase` in 0...1 shifts the wave by one period.
struct Wave: Shape {
    var phase: Double
    var amplitude: CGFloat
    /// Vertical position of the wave's midline as a fraction of height.
    var baseline: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let wavelength = max(rect.height * 3.2, 40)
        let mid = rect.minY + rect.height * baseline
        let shift = CGFloat(phase) * wavelength
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        var x = rect.minX
        while x <= rect.maxX + 2 {
            let y = mid + sin((x + shift) / wavelength * 2 * .pi) * amplitude
            p.addLine(to: CGPoint(x: x, y: y))
            x += 2
        }
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Thin bar for the weekly limit.
struct ThinBar: View {
    var fraction: Double?
    var color: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.border)
                if let fraction {
                    Capsule().fill(color)
                        .frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
                        .animation(.spring(response: 0.6, dampingFraction: 0.85), value: fraction)
                }
            }
        }
        .frame(height: height)
    }
}
