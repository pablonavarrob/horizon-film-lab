import SwiftUI

/// A common base for import, roll details and export. Only the fields scroll,
/// so an explanation and the action it affects always stay together.
struct SheetLayout<Content: View>: View {
    let title: String
    let subtitle: String
    var summary = ""
    var note = ""
    var problem: String?
    var canRetry = false
    var checking = false
    let action: String
    let height: CGFloat
    let cancel: () -> Void
    let accept: () -> Void
    @ViewBuilder let content: () -> Content

    static var width: CGFloat { 620 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HorizonHeaderMark()
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(FUI.heading(16)).accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(FUI.small()).foregroundStyle(FUI.ink)
                        .lineLimit(1).truncationMode(.middle).help(subtitle)
                }
                Spacer(minLength: 6)
                if !summary.isEmpty {
                    Text(summary).font(FUI.small(true)).multilineTextAlignment(.trailing)
                        .frame(maxWidth: 255, alignment: .trailing).fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(FUI.ink)
            .padding(.trailing, 20)
            .frame(height: 62)
            .fascia()
            ScrollView {
                content()
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            FUI.rule.frame(height: 1)
            HStack(spacing: 10) {
                if let problem {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(FUI.errorInk)
                    Text(problem).font(FUI.small(true)).foregroundStyle(FUI.errorInk)
                        .lineLimit(4).truncationMode(.middle).help(problem)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !note.isEmpty {
                    Text(note).font(FUI.small()).foregroundStyle(FUI.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Cancel", action: cancel)
                    .buttonStyle(ConsoleKey(height: 36, minWidth: 86))
                    .keyboardShortcut(.cancelAction)
                Button(action, action: accept)
                    .buttonStyle(StartButton(minWidth: 136))
                    .keyboardShortcut(.defaultAction)
                    .disabled(checking || (problem != nil && !canRetry))
            }
            .padding(.horizontal, 20).padding(.vertical, 13)
            .background(FUI.deck)
        }
        .foregroundStyle(FUI.ink)
        .font(FUI.label())
        .tint(FUI.teal)
        .background(FUI.silver)
        .frame(width: Self.width, height: height)
        .environment(\.colorScheme, .light)
    }
}
