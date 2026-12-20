import SwiftUI

/// One wordmark for the roll chooser, editor and sheets. The cut in the
/// toolbar follows the same angle as the three registration stripes.
struct HorizonMark: View {
    var size: CGFloat = 21

    var body: some View {
        HStack(spacing: size * 0.18) {
            RegistrationStripes()
                .frame(width: size * 0.86, height: size * 0.8)
            Text("Horizon")
                .font(.system(size: size, weight: .heavy)).italic()
                .tracking(-size * 0.025)
        }
        .foregroundStyle(.white)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Horizon")
    }
}

struct RegistrationStripes: View {
    private static let colours = [FUI.hex(0xFF7B68), FUI.hex(0x72EDA2), FUI.hex(0x71CFFF)]

    var body: some View {
        Canvas { context, size in
            // Three 16-unit bars, two 9-unit gaps and a 20-unit slant.
            let unit = size.width / 86
            let cut = size.height / 4
            for (index, colour) in Self.colours.enumerated() {
                let x = CGFloat(index) * 25 * unit
                let width = 16 * unit
                let stripe = Path { path in
                    path.move(to: CGPoint(x: x + cut, y: 0))
                    path.addLine(to: CGPoint(x: x + cut + width, y: 0))
                    path.addLine(to: CGPoint(x: x + width, y: size.height))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    path.closeSubpath()
                }
                context.fill(stripe, with: .color(colour))
            }
        }
    }
}

struct HorizonHeaderMark: View {
    var body: some View {
        HorizonMark()
            .padding(.leading, 15)
            .padding(.trailing, 22)
            .frame(maxHeight: .infinity)
            .background {
                Nameplate().fill(LinearGradient(
                    colors: [FUI.hex(0x087F80), FUI.hex(0x07686D)], startPoint: .top, endPoint: .bottom))
            }
    }

    private struct Nameplate: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: rect.width, y: 0))
                path.addLine(to: CGPoint(x: rect.width - rect.height / 4, y: rect.height))
                path.addLine(to: CGPoint(x: 0, y: rect.height))
                path.closeSubpath()
            }
        }
    }
}

/// Each frame and sprocket follows the same curved film path.
struct FilmRibbon: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            var grid = Path()
            for x in stride(from: 0, to: w, by: 20) {
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: h))
            }
            for y in stride(from: 0, to: h, by: 20) {
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: w, y: y))
            }
            context.stroke(grid, with: .color(.white.opacity(0.06)), lineWidth: 0.5)

            func point(_ t: CGFloat, _ v: CGFloat) -> CGPoint {
                let y = h * 0.87 - 0.33 * t + sin(0.014 * t - 0.7) * 40
                let half = 65 + 0.09 * t
                return CGPoint(x: t + 0.22 * half * v, y: y + v * half)
            }
            func strip(_ start: CGFloat, _ end: CGFloat, _ top: CGFloat, _ bottom: CGFloat) -> Path {
                var path = Path()
                path.move(to: point(start, top))
                let steps = max(2, Int((end - start) / 3))
                for i in 1...steps {
                    path.addLine(to: point(start + CGFloat(i) / CGFloat(steps) * (end - start), top))
                }
                for i in (0...steps).reversed() {
                    path.addLine(to: point(start + CGFloat(i) / CGFloat(steps) * (end - start), bottom))
                }
                path.closeSubpath()
                return path
            }
            let base = strip(-64, w + 64, -1, 1)
            context.fill(base, with: .color(.black.opacity(0.22)))
            context.stroke(base, with: .color(.white.opacity(0.48)), lineWidth: 0.8)
            for index in -1...Int(w / 152) {
                let x = CGFloat(index) * 152 + 46
                let image = strip(x + 3, x + 149, -0.69, 0.69)
                context.fill(image, with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.3), FUI.ring.opacity(0.06)]),
                    startPoint: point(x, -0.7), endPoint: point(x + 150, 0.8)))
                context.stroke(image, with: .color(.white.opacity(0.28)), lineWidth: 0.7)
                for i in 0..<8 {
                    let left = x + CGFloat(i) * 19 + 5
                    for offset in [-0.85, 0.85] as [CGFloat] {
                        let hole = strip(left, left + 9, offset - 0.064, offset + 0.064)
                        context.fill(hole, with: .color(.white.opacity(0.58)))
                    }
                }
            }
        }
    }
}
