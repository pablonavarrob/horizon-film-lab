import SwiftUI

struct ContentView: View {
    @ObservedObject var store: RollStore
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            if store.frames.isEmpty {
                WelcomeView(store: store)
            } else {
                EditorHeader(store: store)
                GeometryReader { area in
                    let compact = area.size.height < 650
                    let width: CGFloat = area.size.width < 1080 ? 310 : 338
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            PictureArea(store: store, compact: compact)
                            if !store.focusMode {
                                Inspector(store: store).frame(width: width)
                            }
                        }
                        if !store.focusMode {
                            CommandBar(store: store, width: width, compact: area.size.width < 1110)
                        }
                    }
                }
                StatusStrip(store: store)
            }
        }
        .frame(minWidth: 960, minHeight: 600)
        .background(FUI.silver)
        .font(FUI.label())
        .tint(FUI.teal)
        .environment(\.colorScheme, .light)
        .overlay {
            if dropping {
                Rectangle().strokeBorder(FUI.ring, lineWidth: 4)
                    .background(FUI.teal.opacity(0.12)).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard !store.isProcessing, !store.isPresentingDialog, let provider = providers.first else {
                return false
            }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in store.accept(url) }
            }
            return true
        }
    }
}

private struct CommandBar: View {
    @ObservedObject var store: RollStore
    let width: CGFloat
    let compact: Bool

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: compact ? 4 : 7) {
                key("F1", "Re-invert", "Re-invert the selected frame") {
                    store.reinvert(selectedOnly: true)
                }.disabled(!store.canReinvertFrame)
                key("F2", "Rotate", "Rotate this frame clockwise") { store.rotate() }
                key("F3", "Rotate All", "Rotate every frame clockwise") { store.rotateAll() }
                FUI.keyEdge.frame(width: 1, height: 24)
                key("F4", "Copy", "Copy corrections from this frame") { store.copyEdit() }
                key("F5", "Paste", "Paste corrections onto this frame") { store.pasteEdit() }
                    .disabled(store.clipboard == nil)
                key("F6", "Paste All", "Paste corrections onto the whole roll") { store.pasteAll() }
                    .disabled(store.clipboard == nil)
                key("H", "Hold", "Apply these corrections to all following frames") { store.hold() }
                    .disabled(store.selected + 1 >= store.frames.count)
            }
            .padding(.horizontal, compact ? 8 : 12)
            HStack(spacing: 8) {
                if store.requiresReinversion && !store.isProcessing {
                    Button("Re-invert Whole Roll") { store.reinvert(selectedOnly: false) }
                        .buttonStyle(StartButton(minWidth: nil))
                        .disabled(!store.canReinvertRoll)
                        .help(store.reinversionMessage)
                } else {
                    Button("Export Frame") { store.exportAll(selectedOnly: true) }
                        .buttonStyle(ConsoleKey(height: 36))
                        .disabled(!store.canExport || store.current == nil)
                        .help("Export selected frame  ⌘E")
                    Button("Export All") { store.exportAll() }
                        .buttonStyle(StartButton(minWidth: nil))
                        .disabled(!store.canExport)
                        .help("Export all frames  ⇧⌘E")
                }
            }
            .padding(.horizontal, 14)
            .frame(width: width, height: 56)
            .overlay(alignment: .leading) { FUI.rule.frame(width: 1).padding(.vertical, 6) }
        }
        .frame(height: 56)
        .background(FUI.silver)
        .bevel()
    }

    private func key(_ shortcut: String, _ title: String, _ tip: String,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let layout = compact ? AnyLayout(VStackLayout(spacing: 1)) : AnyLayout(HStackLayout(spacing: 7))
            layout {
                Text(shortcut).font(FUI.digits).foregroundStyle(FUI.ink)
                    .frame(width: 22, height: 16)
                    .background(FUI.deck)
                    .bevel(inset: true)
                Text(title)
            }
        }
        .buttonStyle(ConsoleKey(height: compact ? 40 : 36, font: FUI.command))
        .accessibilityLabel(title).help("\(tip)  \(shortcut)")
    }
}

private struct StatusStrip: View {
    @ObservedObject var store: RollStore

    private var printLabel: String {
        guard store.usesBuiltInPrintModel,
              let contrast = Paper.contrastChoices.first(where: { $0.value == store.printContrast })
        else { return Paper.modelName }
        return "Horizon RA-4 · \(contrast.label)"
    }

    private var formats: String {
        let selected = [store.wantTIFF ? "TIFF" : nil, store.wantJPEG ? "JPEG" : nil].compactMap { $0 }
        return selected.isEmpty ? "Choose format" : selected.joined(separator: " + ")
    }

    var body: some View {
        let warning = store.hasSaveWarning || (store.requiresReinversion && !store.isProcessing)
        HStack(spacing: 13) {
            if let frame = store.current {
                Text(frame.name).font(FUI.small(true))
                    .truncationMode(.middle).help(frame.url.path)
                if !warning {
                    divider
                    info("internaldrive", store.storageLabel)
                    if !store.lccPaths.isEmpty { info("sun.max", "Flat field · \(store.lccLabel)") }
                    divider
                    info("photo", printLabel)
                    divider
                    Text(formats)
                }
            }
            Spacer(minLength: 0)
            if store.isProcessing {
                ProgressView().controlSize(.small).colorScheme(.dark)
            } else if warning {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(FUI.lit)
            }
            Text(store.displayedStatus)
                .truncationMode(.middle)
                .foregroundStyle(warning ? FUI.lit : Color.white)
                .layoutPriority(1).help(store.displayedStatus)
            if store.isProcessing {
                Button("Cancel") { store.cancelProcessing() }
                    .buttonStyle(ConsoleKey(height: 23, minWidth: 64, font: FUI.small(true)))
                    .fixedSize().help("Cancel processing")
            } else if let folder = store.lastExportFolder, !warning {
                Button("Show Exports") { store.showLastExport() }
                    .buttonStyle(ConsoleKey(height: 23, minWidth: 96, font: FUI.small(true)))
                    .fixedSize()
                    .help("Show the latest export folder in Finder\n\(folder.path)")
            }
        }
        .font(FUI.small()).lineLimit(1)
        .foregroundStyle(.white.opacity(0.84))
        .padding(.horizontal, 15)
        .frame(height: 27)
        .background(FUI.statusBar)
        .bevel(inset: true)
    }

    private var divider: some View { Color.white.opacity(0.24).frame(width: 1, height: 12) }

    private func info(_ icon: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(FUI.caption).accessibilityHidden(true)
            Text(label).truncationMode(.middle).help(label)
        }
    }
}
