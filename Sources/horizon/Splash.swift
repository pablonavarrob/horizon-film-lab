import SwiftUI

/// Launch straight into a working order screen. The film graphic stays here,
/// away from the neutral viewing area used for colour decisions.
struct WelcomeView: View {
    @ObservedObject var store: RollStore

    var body: some View {
        HStack(spacing: 0) {
            MinilabPlate().frame(width: 318)
            VStack(alignment: .leading, spacing: 0) {
                if store.isProcessing {
                    processing
                } else {
                    Text("Open a roll").font(FUI.heading(23))
                    Text("Drop a folder here to import scans or reopen a saved roll.")
                        .font(FUI.label()).foregroundStyle(FUI.muted).padding(.top, 6)
                    HStack(spacing: 10) {
                        Button("Import Roll…") { store.newRoll() }
                            .buttonStyle(StartButton(height: 38, minWidth: nil))
                            .help("Import a folder of scans  ⌘N")
                        Button("Open Roll…") { store.openPanel() }
                            .buttonStyle(ConsoleKey(height: 38))
                            .help("Open a saved roll  ⌘O")
                    }
                    .padding(.top, 19).padding(.bottom, 18)
                    RecentRolls(store: store)
                    Spacer(minLength: 6)
                    if !store.displayedStatus.isEmpty {
                        Text(store.displayedStatus).font(FUI.small())
                            .foregroundStyle(FUI.muted)
                            .lineLimit(3).help(store.displayedStatus)
                    }
                }
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 28)
            .frame(width: 482, height: 436, alignment: .topLeading)
            .background(.white)
            .foregroundStyle(FUI.ink)
        }
        .frame(height: 436)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.black.opacity(0.09)))
        .shadow(color: FUI.deepTeal.opacity(0.12), radius: 22, y: 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FUI.hex(0xE9EAEA))
    }

    private var processing: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            SectionTitle("Processing captures")
            Text(store.rollMetadata.title.isEmpty ? "Importing roll" : store.rollMetadata.title)
                .font(FUI.heading(22)).lineLimit(2)
            ProgressView().progressViewStyle(.linear)
            Text(store.displayedStatus).font(FUI.label()).foregroundStyle(FUI.muted)
                .lineLimit(4).help(store.displayedStatus)
            Button("Cancel Processing") { store.cancelProcessing() }
                .buttonStyle(ConsoleKey(minWidth: 150))
                .padding(.top, 12)
            Spacer()
        }
    }
}

private struct MinilabPlate: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [FUI.hex(0x10898B), FUI.hex(0x076064), FUI.hex(0x093539)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            FilmRibbon().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HorizonMark(size: 40)
                Text("DIGITAL MINILAB")
                    .font(FUI.caption).tracking(2.6)
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.leading, 2)
            }
            .padding(.top, 37).padding(.leading, 31)
        }
        .clipped()
    }
}
