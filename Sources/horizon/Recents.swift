import SwiftUI

/// A read-only snapshot for one recent roll. Loading never creates a workspace
/// or metadata sidecar; a corrupt sidecar stays untouched and is represented as
/// unavailable so the list cannot mistake it for newly empty metadata.
struct RecentRoll: Identifiable {
    let url: URL
    let id: String
    let metadata: RollMetadata?
    let metadataIssue: String?

    var title: String {
        url.lastPathComponent
    }

    var subtitle: String {
        if metadataIssue != nil { return "Metadata unavailable" }
        return metadata?.recentOrderSummary ?? ""
    }

    var tooltip: String {
        var lines = [url.path]
        if let metadata {
            let fields: [(String, String)] = [
                ("Title", metadata.title), ("Stock", metadata.stock),
                ("Format", metadata.format), ("Box ISO", metadata.boxISO),
                ("Shooting EI", metadata.shootingEI), ("Camera", metadata.filmCamera),
                ("Lens", metadata.filmLens), ("Photographic date", metadata.photographDate),
                ("Location", metadata.location), ("Development", metadata.developmentNotes)
            ]
            lines += fields.compactMap { label, value in
                let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : "\(label): \(value)"
            }
            if fields.allSatisfy({ $0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                lines.append("No photographic metadata recorded")
            }
        } else if let metadataIssue {
            lines.append("Metadata unavailable: \(metadataIssue)")
        } else {
            lines.append("No photographic metadata recorded")
        }
        return lines.joined(separator: "\n")
    }

    init(url: URL) {
        self.url = url
        id = url.standardizedFileURL.resolvingSymlinksInPath().path
        let metadataURL = Workspace(anyOf: url).metadata
        guard FileManager.default.fileExists(atPath: metadataURL.path) else {
            metadata = nil
            metadataIssue = nil
            return
        }
        do {
            metadata = try RollPersistence.loadMetadata(from: metadataURL)
            metadataIssue = nil
        } catch {
            metadata = nil
            metadataIssue = error.localizedDescription
        }
    }
}

extension RollStore {
    private nonisolated static let recentsKey = "recentRolls"
    /// Keep eight recent orders; the panel scrolls after four visible rows.
    private nonisolated static let recentsMax = 8

    private nonisolated static var recentPaths: [String] {
        UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
    }

    /// Unavailable drives still count when deciding whether the list can be cleared.
    var hasRecentHistory: Bool { !Self.recentPaths.isEmpty }

    func clearRecents() {
        UserDefaults.standard.removeObject(forKey: Self.recentsKey)
        recents = []
    }

    /// Folders opened before, newest first, filtered to ones still on disk.
    ///
    /// Leave unavailable paths in preferences so rolls on disconnected
    /// volumes return to the list when the drive is mounted.
    nonisolated static func loadRecents() -> [URL] {
        recentPaths.compactMap { path in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    /// Recent list snapshots keep metadata reads out of SwiftUI body updates.
    nonisolated static func loadRecentOrders() -> [RecentRoll] {
        loadRecents().map(RecentRoll.init(url:))
    }

    /// Newest first, de-duplicated by resolved path so the same folder reached
    /// two ways -- dropped once, picked once -- does not appear twice.
    func recordRecent(_ dir: URL) {
        let key = dir.standardizedFileURL.resolvingSymlinksInPath().path
        var paths = Self.recentPaths
        paths.removeAll {
            URL(fileURLWithPath: $0).standardizedFileURL
                .resolvingSymlinksInPath().path == key
        }
        paths.insert(key, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(Self.recentsMax)), forKey: Self.recentsKey)
        refreshRecents()
    }

    func refreshRecents() {
        recents = Self.loadRecentOrders()
    }
}

/// Open a roll or edit its metadata without loading any previews.
struct RecentRolls: View {
    @ObservedObject var store: RollStore

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                SectionTitle("Recent orders")
                if !store.recents.isEmpty {
                    Text("\(store.recents.count)").font(FUI.digits).foregroundStyle(FUI.muted)
                }
                Spacer()
                if store.hasRecentHistory {
                    Button("Clear…") { store.confirmClearRecents() }
                        .buttonStyle(ToolKey(height: 24))
                        .disabled(!store.canManageRecents)
                        .accessibilityLabel("Clear recent folders")
                        .help("Clear the recent list without deleting any files")
                }
            }
            .frame(height: 24)
            FUI.rule.frame(height: 1)
            if store.recents.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film").font(.system(size: 26, weight: .light))
                    Text(store.hasRecentHistory ? "Recent folders are currently unavailable."
                                                : "Rolls you open will appear here.")
                        .font(FUI.label())
                }
                .foregroundStyle(FUI.muted)
                .frame(maxWidth: .infinity, minHeight: 138)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.recents) { roll in
                            Row(roll: roll, store: store)
                        }
                    }
                }
                .frame(maxHeight: CGFloat(min(store.recents.count, 4) * 48))
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .onAppear { store.refreshRecents() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            store.refreshRecents()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            store.refreshRecents()
        }
    }

    private struct Row: View {
        let roll: RecentRoll
        @ObservedObject var store: RollStore
        @State private var hovered = false

        var body: some View {
            HStack(spacing: 6) {
                Button { store.accept(roll.url) } label: {
                    HStack(spacing: 12) {
                        RollFolder()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(roll.title).font(FUI.label(true))
                            if !roll.subtitle.isEmpty {
                                Text(roll.subtitle).font(FUI.small()).foregroundStyle(FUI.muted)
                            }
                        }
                        .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(roll.tooltip)
                Button { store.editRecentMetadata(roll.url) } label: {
                    Image(systemName: "pencil").font(.system(size: 14, weight: .medium))
                }
                .buttonStyle(ToolKey())
                .accessibilityLabel("Edit metadata for \(roll.title)")
                .disabled(!store.canManageRecents)
                .help("Edit photographic metadata")
            }
            .padding(.horizontal, 8).frame(height: 48)
            .background(hovered ? FUI.teal.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .onHover { hovered = $0 }
        }
    }
}
