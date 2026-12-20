import SwiftUI

/// The colour of the machine and the white print surround are independent.
/// Accent colours follow the original Horizon console.
enum FUI {
    static func hex(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double(value >> 16 & 255) / 255,
              green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }

    // A fixed white reference, even with macOS in dark appearance.
    static let paper = Color(.sRGB, white: 1, opacity: 1)
    static let silver = hex(0xD1D2D2)
    static let deck = hex(0xC3C5C5)
    static let rule = hex(0x96999B)
    static let keyEdge = hex(0x626667)
    static let fieldRO = hex(0xDFE0E0)
    static let ink = hex(0x141718)
    static let muted = hex(0x414748)
    static let hint = hex(0x686E70)
    static let errorInk = hex(0x86231B)
    static let teal = hex(0x00686D)
    static let deepTeal = hex(0x064447)
    static let tealBar = hex(0x36AFAF)
    static let start = hex(0x12B58C)
    static let lit = hex(0xFEFD9B)
    static let ring = hex(0x47DF37)
    static let film = hex(0xB5B7B8)
    static let statusBar = hex(0x4E5254)
    static let fascia = LinearGradient(colors: [hex(0x70E2E1), hex(0x43C1C1), hex(0x229C9D)],
                                       startPoint: .top, endPoint: .bottom)

    // The bright strips identify the lights. Their labels use darker inks.
    static let barC = hex(0x01B5EF)
    static let barM = hex(0xE7007B)
    static let barY = hex(0xFFF200)
    static let barD = hex(0x101010)
    static let inkCyan = hex(0x005D7B)
    static let inkRed = hex(0xA51414)
    static let inkMagenta = hex(0x9D0052)
    static let inkGreen = hex(0x075F20)
    static let inkYellow = hex(0x6E5F00)
    static let inkBlue = hex(0x142EAA)

    /// Tahoma on the keys, Lucida Grande on titles, Monaco on instrument scales.
    /// The explicit faces avoid simulated weights in the small labels.
    static func label(_ bold: Bool = false) -> Font {
        .custom(bold ? "Tahoma-Bold" : "Tahoma", fixedSize: 13)
    }
    static func small(_ bold: Bool = false) -> Font {
        .custom(bold ? "Tahoma-Bold" : "Tahoma", fixedSize: 12)
    }
    static func value() -> Font { .custom("Tahoma-Bold", fixedSize: 17) }
    static func heading(_ size: CGFloat = 15) -> Font {
        .custom("LucidaGrande-Bold", fixedSize: size)
    }
    static let command = Font.custom("LucidaGrande", fixedSize: 12)
    static let caption = Font.custom("Tahoma-Bold", fixedSize: 11)
    static let digits = Font.custom("Monaco", fixedSize: 11)
    static let code = Font.custom("Monaco", fixedSize: 12)
}

/// One point of light along the top and left, a shadow on the other two
/// edges. Reversing them recesses fields and pressed buttons into the panel.
private struct Bevel: View {
    let inset: Bool

    var body: some View {
        let light = Color.white.opacity(0.91)
        let shade = Color.black.opacity(0.34)
        let upper = inset ? shade : light
        let lower = inset ? light : shade
        Color.clear
            .overlay(alignment: .top) { upper.frame(height: 1) }
            .overlay(alignment: .leading) { upper.frame(width: 1) }
            .overlay(alignment: .bottom) { lower.frame(height: 1) }
            .overlay(alignment: .trailing) { lower.frame(width: 1) }
            .allowsHitTesting(false)
    }
}

extension View {
    func bevel(inset: Bool = false) -> some View {
        overlay(Bevel(inset: inset))
    }

    func consoleField(focused: Bool = false, readOnly: Bool = false) -> some View {
        background(readOnly ? FUI.fieldRO : .white)
            .overlay {
                Rectangle().strokeBorder(focused ? FUI.teal : FUI.keyEdge, lineWidth: focused ? 2 : 1)
                    .padding(1)
                    .allowsHitTesting(false)
            }
            .bevel(inset: true)
    }

    func fascia() -> some View {
        background(FUI.fascia)
            .overlay(alignment: .top) { Color.white.opacity(0.8).frame(height: 1) }
            .overlay(alignment: .bottom) { FUI.deepTeal.opacity(0.8).frame(height: 1) }
    }
}

/// A short travel key. The field stays yellow for as long as its setting applies.
struct ConsoleKey: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var height: CGFloat = 32
    var minWidth: CGFloat?
    var lit = false
    var font: Font = FUI.label()

    func makeBody(configuration: Configuration) -> some View {
        KeyFace(label: configuration.label, pressed: configuration.isPressed, enabled: enabled,
                height: height, minWidth: minWidth, lit: lit, font: font)
    }

    private struct KeyFace: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let enabled: Bool
        let height: CGFloat
        let minWidth: CGFloat?
        let lit: Bool
        let font: Font
        @State private var hovered = false

        var body: some View {
            label
                .font(font)
                .lineLimit(1)
                .foregroundStyle(FUI.ink)
                .offset(x: pressed ? 1 : 0, y: pressed ? 1 : 0)
                .frame(minWidth: minWidth, maxWidth: minWidth == nil ? .infinity : nil)
                .frame(height: height)
                .background(KeySurface(pressed: pressed, lit: lit, hot: enabled && hovered))
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .opacity(enabled ? 1 : 0.52)
                .accessibilityAddTraits(lit ? .isSelected : [])
        }
    }
}

struct KeySurface: View {
    let pressed: Bool
    var lit = false
    var hot = false

    var body: some View {
        let down = pressed || lit
        let top = lit ? FUI.lit : FUI.hex(hot ? 0xFAFAFA : 0xEEEEEE)
        let bottom = lit ? FUI.hex(0xF9F59B) : FUI.hex(hot ? 0xDFE8E8 : 0xD8D8D8)
        LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
            .overlay(pressed ? Color.black.opacity(0.08) : .clear)
            .overlay(Bevel(inset: down).padding(1))
            .overlay(Rectangle().strokeBorder(hot ? FUI.teal : FUI.keyEdge))
            .clipShape(RoundedRectangle(cornerRadius: 1.5))
    }
}

/// The original green Start key has one round end, with a narrow highlight.
struct StartButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var height: CGFloat = 36
    var minWidth: CGFloat? = 112
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = UnevenRoundedRectangle(cornerRadii: .init(
            topLeading: 2, bottomLeading: 2,
            bottomTrailing: height / 2, topTrailing: height / 2))
        let pressed = configuration.isPressed
        let face = pressed ? FUI.hex(0x0AA584) : (hovered ? FUI.hex(0x2CD4AB) : FUI.start)
        return configuration.label
            .font(FUI.label(true))
            .foregroundStyle(FUI.ink)
            .lineLimit(1)
            .offset(y: pressed ? 1 : 0)
            .padding(.horizontal, 12)
            .frame(minWidth: minWidth, maxWidth: minWidth == nil ? .infinity : nil)
            .frame(height: height)
            .background {
                shape.fill(LinearGradient(colors: [face, face.opacity(0.92)],
                                          startPoint: .bottom, endPoint: .top))
                    .overlay(shape.strokeBorder(FUI.deepTeal))
                    .overlay(shape.strokeBorder(LinearGradient(
                        colors: [.white.opacity(0.68), .black.opacity(0.08)],
                        startPoint: pressed ? .bottom : .top, endPoint: pressed ? .top : .bottom))
                        .padding(1))
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
            .opacity(enabled ? 1 : 0.52)
    }
}

/// Low emphasis tools on the shelf, recent-roll list and instrument headers.
struct ToolKey: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var height: CGFloat = 26
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(FUI.caption).lineLimit(1)
            .foregroundStyle(FUI.ink)
            .padding(.horizontal, 6)
            .frame(minWidth: height, minHeight: height)
            .background {
                if enabled && (hovered || configuration.isPressed) {
                    Color.white.opacity(0.25).bevel(inset: configuration.isPressed)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .opacity(enabled ? 1 : 0.46)
    }
}

/// The engraved rules echo the ridges either side of a classic Mac window title.
struct InstrumentTitle: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: 10) {
            grooves
            Text(title).font(FUI.heading(14)).fixedSize()
            grooves
        }
        .padding(.horizontal, 62)
        .foregroundStyle(FUI.ink)
        .frame(maxWidth: .infinity, minHeight: 26)
        .background(FUI.tealBar)
        .bevel(inset: true)
        .accessibilityAddTraits(.isHeader)
    }

    private var grooves: some View {
        VStack(spacing: 2) {
            ForEach(0..<3) { _ in
                VStack(spacing: 0) {
                    Color.black.opacity(0.19)
                    Color.white.opacity(0.38)
                }
                .frame(height: 2)
            }
        }
        .accessibilityHidden(true)
    }
}

struct SectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(FUI.heading(13))
            .foregroundStyle(FUI.ink)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A small manila folder drawn on a 22-point grid for roll actions.
struct RollFolder: View {
    var body: some View {
        Canvas { context, _ in
            let outline = FUI.hex(0x664F2D)
            let back = Path { p in
                p.move(to: CGPoint(x: 1, y: 16))
                p.addLine(to: CGPoint(x: 1, y: 2))
                p.addLine(to: CGPoint(x: 8, y: 2))
                p.addLine(to: CGPoint(x: 10, y: 4))
                p.addLine(to: CGPoint(x: 19, y: 4))
                p.addLine(to: CGPoint(x: 19, y: 16))
                p.closeSubpath()
            }
            context.fill(back, with: .color(FUI.hex(0xD3A349)))
            context.stroke(back, with: .color(outline), lineWidth: 1)
            context.fill(Path(CGRect(x: 3, y: 5, width: 15, height: 7)), with: .color(.white))
            let flap = Path { p in
                p.move(to: CGPoint(x: 1, y: 16))
                p.addLine(to: CGPoint(x: 4, y: 7))
                p.addLine(to: CGPoint(x: 21, y: 7))
                p.addLine(to: CGPoint(x: 18, y: 16))
                p.closeSubpath()
            }
            context.fill(flap, with: .linearGradient(
                Gradient(colors: [FUI.hex(0xFFF2B3), FUI.hex(0xF3C466)]),
                startPoint: CGPoint(x: 9, y: 7), endPoint: CGPoint(x: 9, y: 16)))
            context.stroke(flap, with: .color(outline), lineWidth: 1)
        }
        .frame(width: 22, height: 18)
        .accessibilityHidden(true)
    }
}
