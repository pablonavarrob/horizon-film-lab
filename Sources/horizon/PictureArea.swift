import SwiftUI

/// The strip and review grid use the same film order and selection. Keyboard
/// navigation scrolls only far enough to bring the requested frame into view.
struct PictureArea: View {
    @ObservedObject var store: RollStore
    let compact: Bool

    var body: some View {
        VStack(spacing: 0) {
            if store.reviewGrid {
                FilmTray(store: store, layout: .grid(store.gridSize))
            } else {
                ZStack {
                    FUI.paper
                    if let frame = store.current {
                        StageImage(frame: frame)
                    }
                }
                .bevel(inset: true)
                .padding([.top, .leading, .trailing], store.focusMode ? 0 : 4)
                if !store.focusMode {
                    FilmTray(store: store, layout: .strip)
                        .frame(height: compact ? 106 : 128)
                }
            }
        }
        .background(FUI.silver)
    }
}

private struct StageImage: View {
    @ObservedObject var frame: FrameItem

    var body: some View {
        if let image = frame.image {
            Image(decorative: image, scale: 1).resizable().scaledToFit().padding(14)
                .accessibilityLabel(frame.name)
        } else if let error = frame.loadError {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").font(.title2)
                Text("Could not load this frame").font(FUI.heading())
                Text(error).font(FUI.small()).multilineTextAlignment(.center)
                Button("Retry") { Task { await frame.reload() } }
                    .buttonStyle(ConsoleKey(minWidth: 90))
            }
            .foregroundStyle(FUI.ink).padding(22)
            .frame(maxWidth: 390)
            .background(FUI.silver, in: RoundedRectangle(cornerRadius: 8))
        } else {
            ProgressView().controlSize(.small).padding(10)
                .background(.regularMaterial, in: Circle())
        }
    }
}

enum FilmLayout: Equatable {
    case strip
    case grid(Int)

    var rows: Int {
        switch self {
        case .strip: return 1
        case .grid(12): return 3
        case .grid: return 2
        }
    }

    var columns: Int {
        switch self {
        case .strip: return 6
        case .grid(let count): return count / rows
        }
    }

    var gap: CGFloat { self == .strip ? 6 : 9 }

    func tileSize(in area: CGSize) -> CGSize {
        let width = (area.width - CGFloat(columns - 1) * gap) / CGFloat(columns)
        let height = (area.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
        return CGSize(width: max(1, width), height: max(1, height))
    }
}

private struct FilmTray: View {
    @ObservedObject var store: RollStore
    let layout: FilmLayout

    var body: some View {
        GeometryReader { area in
            let size = layout.tileSize(in: area.size)
            let rows = Array(repeating: GridItem(.fixed(size.height), spacing: layout.gap),
                             count: layout.rows)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHGrid(rows: rows, alignment: .top, spacing: layout.gap) {
                        ForEach(Array(store.frames.enumerated()), id: \.element.id) { index, frame in
                            FilmTile(frame: frame, index: index, selected: store.selected == index,
                                     grid: layout != .strip,
                                     select: { store.select(index) },
                                     open: { store.select(index); store.reviewGrid = false })
                                .frame(width: size.width, height: size.height)
                                .id(index)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: store.selected, initial: true) { _, index in reader.scrollTo(index) }
                .onChange(of: size) { _, _ in reader.scrollTo(store.selected) }
            }
        }
        .padding(layout == .strip ? 7 : 5)
        .background(FUI.film)
        .bevel(inset: true)
        .padding(4)
    }
}

private struct FilmTile: View {
    @ObservedObject var frame: FrameItem
    let index: Int
    let selected: Bool
    let grid: Bool
    let select: () -> Void
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: select) {
            VStack(spacing: 0) {
                ZStack {
                    FUI.paper
                    if let image = frame.image {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .padding(grid ? 7 : 5)
                    } else if frame.loadError != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange, .black)
                    } else {
                        Image(systemName: "photo").foregroundStyle(FUI.hint)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                caption
            }
            .background(selected ? FUI.statusBar : FUI.silver)
            .bevel(inset: true)
            .overlay {
                Rectangle()
                    .strokeBorder(selected ? FUI.ring : (hovered ? FUI.teal : FUI.keyEdge.opacity(0.75)),
                                  lineWidth: selected ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .simultaneousGesture(TapGesture(count: 2).onEnded { if grid { open() } })
        .accessibilityLabel("Frame \(index + 1), \(frame.name)")
        .accessibilityValue(frame.edit.isNeutral ? "No corrections" : frame.edit.summary())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(tooltip)
    }

    private var caption: some View {
        let summary = frame.edit.summary(compact: true)
        return HStack(spacing: 5) {
            Text(String(format: "%02d", index + 1))
                .font(FUI.caption)
                .foregroundStyle(FUI.ink)
                .padding(.horizontal, 4).frame(minWidth: 23, minHeight: 16)
                .background(selected ? FUI.ring : Color.white)
                .bevel(inset: true)
                .fixedSize()
            if grid {
                Text(frame.name).font(FUI.small()).foregroundStyle(selected ? .white : FUI.ink)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if !summary.isEmpty {
                ViewThatFits(in: .horizontal) {
                    Text(summary).font(FUI.digits).fixedSize()
                    Text(summary).font(.custom("Tahoma", fixedSize: 11)).fixedSize()
                    Image(systemName: "slider.horizontal.3").font(FUI.caption)
                }
                .foregroundStyle(selected ? FUI.lit : FUI.ink)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(height: grid ? 28 : 24)
        .overlay(alignment: .top) { FUI.keyEdge.opacity(0.5).frame(height: 1) }
    }

    private var tooltip: String {
        var lines = [frame.name]
        if !frame.edit.isNeutral { lines.append(frame.edit.summary()) }
        if frame.loaded { lines.append(String(format: "LATD %.3f", frame.autoLight)) }
        if let error = frame.loadError { lines.append(error) }
        if grid { lines.append("Double-click to open in Frame view") }
        return lines.joined(separator: "\n")
    }
}
