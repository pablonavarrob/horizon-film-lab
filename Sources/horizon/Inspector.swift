import SwiftUI

struct Inspector: View {
    @ObservedObject var store: RollStore

    var body: some View {
        GeometryReader { area in
            let compact = area.size.height < 630
            let short = area.size.height < 542
            ScrollView {
                if let frame = store.current {
                    VStack(spacing: 0) {
                        PrinterLights(store: store, frame: frame, compact: compact, short: short)
                        ToneControls(store: store, frame: frame, compact: compact, short: short)
                        ScopeControls(store: store, frame: frame, compact: compact)
                    }
                    .frame(minHeight: area.size.height - 8, alignment: .top)
                    .padding(.horizontal, 9).padding(.top, 8)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(FUI.silver)
        .bevel()
        .padding([.top, .trailing, .bottom], 4)
    }
}

private struct ResetKey: View {
    let name: String
    let enabled: Bool
    let reset: () -> Void

    var body: some View {
        Button(action: reset) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.counterclockwise")
                Text("Reset")
            }
        }
        .buttonStyle(ToolKey(height: 24))
        .accessibilityLabel("Reset \(name)").help("Reset \(name)")
        .disabled(!enabled)
    }
}

private struct PrinterLights: View {
    @ObservedObject var store: RollStore
    @ObservedObject var frame: FrameItem
    let compact: Bool
    let short: Bool

    var body: some View {
        let edit = frame.edit
        VStack(spacing: compact ? 5 : 8) {
            InstrumentTitle("Colour / Density")
                .overlay(alignment: .trailing) {
                    ResetKey(name: "colour and density", enabled: edit.hasPrinterChanges) {
                        store.resetPrinterLights()
                    }
                }
            row("C", value: edit.cyan, bar: FUI.barC,
                minus: ("Red", FUI.inkRed, "4"), plus: ("Cyan", FUI.inkCyan, "7")) {
                store.bump(cyan: $0)
            }
            row("M", value: edit.magenta, bar: FUI.barM,
                minus: ("Green", FUI.inkGreen, "5"), plus: ("Magenta", FUI.inkMagenta, "8")) {
                store.bump(magenta: $0)
            }
            row("Y", value: edit.yellow, bar: FUI.barY,
                minus: ("Blue", FUI.inkBlue, "6"), plus: ("Yellow", FUI.inkYellow, "9")) {
                store.bump(yellow: $0)
            }
            row("D", value: edit.density, bar: FUI.barD,
                minus: ("Lighter", FUI.ink, "↓"), plus: ("Darker", FUI.ink, "↑")) {
                store.bump(density: $0)
            }
        }
        .padding(.bottom, compact ? 9 : 15)
    }

    private var step: Int { NSEvent.modifierFlags.contains(.shift) ? 3 : 1 }

    private typealias LightKey = (label: String, ink: Color, shortcut: String)

    /// The signed value resets only this light, preserving automatic roll correction.
    private func row(_ key: String, value: Int, bar: Color, minus: LightKey, plus: LightKey,
                     action: @escaping (Int) -> Void) -> some View {
        let height: CGFloat = short ? 29 : (compact ? 32 : 37)
        let limit = key == "D" ? Paper.densRange : Paper.cmyRange
        let name = key == "D" ? "density" : plus.label.lowercased()
        return HStack(spacing: 6) {
            Text(key).font(FUI.heading(15))
                .foregroundStyle(FUI.ink).frame(width: 16)
            Button { action(-step) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "minus").font(FUI.caption)
                    Text(minus.label).foregroundStyle(minus.ink)
                }
            }
            .buttonStyle(ConsoleKey(height: height, font: FUI.label(true)))
            .disabled(value <= -limit)
            .help("\(minus.label)  \(minus.shortcut)   ·   Shift for 3 steps")
            .accessibilityLabel("\(minus.label), decrease \(name)")
            Button { action(-value) } label: {
                Text(Edit.keyLabel(value))
                    .font(FUI.value())
                    .foregroundStyle(value == 0 ? FUI.muted : FUI.ink)
                    .padding(.bottom, 3)
                    .frame(width: 58, height: height)
                    .consoleField()
                    .overlay(alignment: .bottom) {
                        bar.frame(height: 4).padding(.horizontal, 2).padding(.bottom, 2)
                    }
            }
            .buttonStyle(.plain)
            .help("Reset \(name) to zero")
            .accessibilityLabel("Reset \(name)").accessibilityValue(Edit.keyLabel(value))
            Button { action(step) } label: {
                HStack(spacing: 6) {
                    Text(plus.label).foregroundStyle(plus.ink)
                    Image(systemName: "plus").font(FUI.caption)
                }
            }
            .buttonStyle(ConsoleKey(height: height, font: FUI.label(true)))
            .disabled(value >= limit)
            .help("\(plus.label)  \(plus.shortcut)   ·   Shift for 3 steps")
            .accessibilityLabel("\(plus.label), increase \(name)")
        }
    }
}

private struct ToneControls: View {
    @ObservedObject var store: RollStore
    @ObservedObject var frame: FrameItem
    let compact: Bool
    let short: Bool
    private var keyHeight: CGFloat { short ? 25 : (compact ? 26 : 30) }

    /// At laptop height the titles move to the left, leaving room for a
    /// complete scope and its numeric readouts without shrinking the image.
    private var layout: AnyLayout {
        short ? AnyLayout(HStackLayout(spacing: 5))
              : AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
    }

    private func axisTitle(_ title: String) -> some View {
        Text(title).font(short ? FUI.caption : FUI.small(true))
            .frame(width: short ? 63 : nil, alignment: .leading)
    }

    var body: some View {
        let edit = frame.edit
        let range = store.newCurve ? -3...3 : -3...2
        let active = min(range.upperBound, edit.gradation)
        VStack(spacing: compact ? 7 : 11) {
            InstrumentTitle("Tone Adjustment")
                .overlay(alignment: .trailing) {
                    ResetKey(name: "highlights, shadows and contrast", enabled: edit.hasToneChanges) {
                        store.resetTone()
                    }
                }
            axis("Highlights", edit.high) { store.setHigh($0) }
            axis("Shadows", edit.shadow) { store.setShadow($0) }
            layout {
                HStack(spacing: 0) {
                    axisTitle("Contrast")
                    if !short {
                        Spacer()
                        Text(contrastName(active)).font(FUI.small()).foregroundStyle(FUI.muted)
                    }
                }
                HStack(spacing: 3) {
                    ForEach(range, id: \.self) { value in
                        Button(Edit.keyLabel(value)) { store.setGradation(value) }
                            .buttonStyle(ConsoleKey(height: keyHeight, lit: active == value,
                                                    font: FUI.small(active == value)))
                            .help(contrastName(value))
                            .accessibilityLabel("Contrast \(contrastName(value))")
                    }
                }
            }
        }
        .foregroundStyle(FUI.ink)
        .padding(.bottom, compact ? 9 : 15)
    }

    private func axis(_ title: String, _ selected: Paper.Grade,
                      set: @escaping (Paper.Grade) -> Void) -> some View {
        layout {
            axisTitle(title)
            HStack(spacing: 3) {
                ForEach(Paper.Grade.allCases) { grade in
                    Button(short ? grade.title.replacingOccurrences(of: " ", with: "") : grade.title) { set(grade) }
                        .buttonStyle(ConsoleKey(height: keyHeight, lit: selected == grade,
                                                font: short && selected == grade ? FUI.caption : FUI.small(selected == grade)))
                        .accessibilityLabel("\(title) \(grade.title)")
                }
            }
        }
    }

    private func contrastName(_ step: Int) -> String {
        switch step {
        case 0: return "Normal"
        case ...(-1): return "Soft \(abs(step))"
        default: return "Hard \(step)"
        }
    }
}

private struct ScopeControls: View {
    @ObservedObject var store: RollStore
    @ObservedObject var frame: FrameItem
    let compact: Bool

    var body: some View {
        VStack(spacing: compact ? 6 : 9) {
            Button { store.showScopes.toggle() } label: {
                InstrumentTitle("Scopes")
                    .overlay(alignment: .leading) {
                        Image(systemName: store.showScopes ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill")
                            .font(.system(size: 9)).foregroundStyle(FUI.ink)
                            .padding(.leading, 10)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(store.showScopes ? "Expanded" : "Collapsed")
            if store.showScopes {
                HStack(spacing: 4) {
                    ForEach(RollStore.ScopeMode.allCases, id: \.self) { mode in
                        Button(mode.label) { store.scopeMode = mode }
                            .buttonStyle(ConsoleKey(height: compact ? 25 : 27, lit: store.scopeMode == mode,
                                                    font: FUI.small(store.scopeMode == mode)))
                    }
                }
                Group {
                    switch store.scopeMode {
                    case .histogram: Scope(scopes: frame.scopes)
                    case .parade: ParadeView(parade: frame.parade)
                    }
                }
                .frame(minHeight: 54, idealHeight: 54, maxHeight: 180)
                .bevel(inset: true)
                .accessibilityLabel("\(store.scopeMode.label) for \(frame.name)")
            }
            if let levels = frame.levels {
                HStack {
                    Text(String(format: "RGB  %.3f – %.3f", levels.lo, levels.hi))
                    Spacer()
                    Text(String(format: "LATD  %.3f", frame.autoLight))
                }
                .font(FUI.digits).foregroundStyle(FUI.muted)
                .help("Shared black and white points and large-area transmission density")
            }
        }
        .padding(.bottom, compact ? 9 : 15)
    }
}
