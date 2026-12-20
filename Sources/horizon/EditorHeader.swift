import SwiftUI

struct EditorHeader: View {
    @ObservedObject var store: RollStore

    var body: some View {
        HStack(spacing: 12) {
            HorizonHeaderMark()
            roll
            Spacer(minLength: 0)
            navigation
            ViewKeys(store: store)
            rule
            HStack(spacing: 6) {
                Button { store.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!store.canUndo)
                    .accessibilityLabel("Undo").help("Undo  ⌘Z")
                Button { store.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!store.canRedo)
                    .accessibilityLabel("Redo").help("Redo  ⇧⌘Z")
                BeforeKey(store: store).padding(.horizontal, 3)
                Button { store.toggleFocus() } label: {
                    Image(systemName: store.focusMode
                          ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(RoundTool(active: store.focusMode))
                .accessibilityLabel(store.focusMode ? "Exit focus mode" : "Focus mode")
                .help(store.focusMode ? "Show controls  F or Esc" : "Hide controls  F")
            }
            .buttonStyle(RoundTool())
        }
        .foregroundStyle(FUI.ink)
        .padding(.trailing, 12)
        .frame(height: 48)
        .fascia()
    }

    private var rule: some View {
        HStack(spacing: 0) {
            FUI.deepTeal.opacity(0.42)
            Color.white.opacity(0.52)
        }
        .frame(width: 2, height: 26)
    }

    private var roll: some View {
        let title = store.rollMetadata.title.isEmpty ? "Roll" : store.rollMetadata.title
        let subtitle = store.rollMetadata.recentOrderSummary
        return HStack(spacing: 10) {
            Menu {
                Button("Import Roll…", systemImage: "plus") { store.newRoll() }
                Button("Open Roll…", systemImage: "folder") { store.openPanel() }
                Button("Close Roll", systemImage: "house") { store.closeRoll() }
                Divider()
                Button("Roll Settings…", systemImage: "slider.horizontal.3") { store.editRollDetails() }
                Button("Re-invert Whole Roll", systemImage: "arrow.triangle.2.circlepath") {
                    store.reinvert(selectedOnly: false)
                }.disabled(!store.canReinvertRoll)
            } label: {
                HStack(spacing: 5) {
                    RollFolder()
                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7))
                }
                .frame(height: 30).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(ToolKey(height: 30))
            .menuIndicator(.hidden).tint(FUI.ink).fixedSize()
            .accessibilityLabel("Roll actions").help("Import, open, close or manage rolls")
            Button { store.editRollDetails() } label: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(title).font(FUI.heading())
                        Image(systemName: "pencil").font(.system(size: 12, weight: .semibold))
                    }
                    if !subtitle.isEmpty {
                        Text(subtitle).font(FUI.small()).foregroundStyle(FUI.ink)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Roll settings for \(title)")
            .help([title, subtitle, "Edit roll settings"].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        .disabled(store.workspace == nil || store.isProcessing)
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            Button { store.step(-1) } label: { Image(systemName: "arrowtriangle.left.fill") }
                .disabled(store.selected == 0)
                .accessibilityLabel("Previous frame").help("Previous frame  ←")
            Text(String(format: "%02d / %02d", store.selected + 1, store.frames.count))
                .font(FUI.code)
                .padding(.horizontal, 8)
                .frame(height: 30)
                .consoleField(readOnly: true)
                .accessibilityLabel("Frame \(store.selected + 1) of \(store.frames.count)")
            Button { store.step(1) } label: { Image(systemName: "arrowtriangle.right.fill") }
                .disabled(store.selected + 1 >= store.frames.count)
                .accessibilityLabel("Next frame").help("Next frame  →")
        }
        .buttonStyle(ConsoleKey(height: 30, minWidth: 30, font: .system(size: 10)))
        .fixedSize()
    }
}

/// The small round tools on the original minilab header.
private struct RoundTool: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var active = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let down = active || configuration.isPressed
        let lens = LinearGradient(colors: [FUI.hex(0x3BB9BB), FUI.teal],
                                  startPoint: .top, endPoint: .bottom)
        return configuration.label
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(down ? FUI.ink : .white)
            .frame(width: 28, height: 28)
            .background {
                Circle().fill(lens)
                    .overlay(Circle().fill(down ? FUI.lit : .clear))
                    .overlay(Circle().strokeBorder(FUI.deepTeal))
                    .overlay(Circle().strokeBorder(.white.opacity(hovered ? 1 : 0.65)).padding(1))
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .opacity(enabled ? 1 : 0.48)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct ViewKeys: View {
    @ObservedObject var store: RollStore

    var body: some View {
        HStack(spacing: 1) {
            mode("Frame", icon: "rectangle", grid: false)
            mode("Grid", icon: "square.grid.2x2", grid: true)
            if store.reviewGrid {
                Menu {
                    ForEach([6, 8, 12], id: \.self) { size in
                        Button { store.gridSize = size } label: {
                            if size == store.gridSize {
                                Label("\(size) frames", systemImage: "checkmark")
                            } else { Text("\(size) frames") }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text("\(store.gridSize)").font(FUI.small(true))
                        Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7))
                    }
                }
                .menuStyle(.button).buttonStyle(ConsoleKey(height: 30, minWidth: 43))
                .menuIndicator(.hidden).tint(FUI.ink)
                .help("Frames per grid").accessibilityLabel("Grid size, \(store.gridSize)")
            }
        }
        .fixedSize()
    }

    private func mode(_ title: String, icon: String, grid: Bool) -> some View {
        Button { store.reviewGrid = grid } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12, weight: .medium))
                Text(title)
            }
        }
        .buttonStyle(ConsoleKey(height: 30, minWidth: 74,
                                lit: store.reviewGrid == grid, font: FUI.small(store.reviewGrid == grid)))
        .help("\(title) view  ⌘G")
    }
}

/// Gesture state also resets when a drag is cancelled outside the key.
private struct BeforeKey: View {
    @ObservedObject var store: RollStore
    @GestureState private var pressed = false
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.lefthalf.filled").font(.system(size: 12))
            Text("Before")
            Text("B").font(FUI.digits).foregroundStyle(FUI.muted)
        }
        .font(FUI.small(true))
        .fixedSize()
        .padding(.horizontal, 10).frame(height: 30)
        .background(KeySurface(pressed: pressed, lit: store.showBefore, hot: hovered))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .gesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true })
        .onChange(of: pressed) { _, down in store.showBefore = down }
        .onDisappear { if pressed { store.showBefore = false } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Compare before edits")
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(store.showBefore ? "Before" : "Edited")
        .accessibilityAction { store.showBefore.toggle() }
        .help("Hold to see this frame without corrections  B")
    }
}
