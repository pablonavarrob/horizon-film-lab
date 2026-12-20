import Foundation

enum RollPersistence {
    static func write<T: Encodable>(_ value: T, to url: URL, backup: Bool = true) throws {
        let previous = backup ? try existingData(at: url) : nil
        try write(value, to: url, preserving: previous)
    }

    fileprivate static func existingData(at url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    /// Back up the same bytes that were read for validation or merging.
    fileprivate static func write<T: Encodable>(_ value: T, to url: URL, preserving previous: Data?) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        guard previous != data else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        if let previous {
            try previous.write(to: url.appendingPathExtension("backup"), options: .atomic)
        }
        try data.write(to: url, options: .atomic)
    }

    static func saveMetadata(_ metadata: RollMetadata, to url: URL) throws {
        // Never replace an unreadable file with an apparently empty new roll.
        let previous = try existingData(at: url)
        if let previous { _ = try JSONDecoder().decode(RollMetadata.self, from: previous) }
        try write(metadata, to: url, preserving: previous)
    }

    static func loadMetadata(from url: URL) throws -> RollMetadata {
        guard FileManager.default.fileExists(atPath: url.path) else { return RollMetadata() }
        return try JSONDecoder().decode(RollMetadata.self, from: Data(contentsOf: url))
    }
}

/// Only the main actor reads live edits. A serial queue can commit these
/// values while the operator continues navigating or adjusting the picture.
struct EditSnapshot: Sendable {
    private let workspace: Workspace
    private let frames: [(String, Edit)]

    @MainActor
    init(workspace: Workspace, frames: [FrameItem]) {
        self.workspace = workspace
        self.frames = frames.map { ($0.name, $0.edit) }
    }

    func save() throws {
        let url = workspace.edits
        let previous = try RollPersistence.existingData(at: url)
        // Leave corrections for temporarily absent or regrouped frames intact.
        var edits = try previous.map { try JSONDecoder().decode([String: Edit].self, from: $0) } ?? [:]
        for (name, edit) in frames {
            edits[name] = edit.isNeutral ? nil : edit
        }
        if previous != nil || !edits.isEmpty {
            try RollPersistence.write(edits, to: url, preserving: previous)
        }
    }
}

/// Cooperative cancellation is shared by synchronous image workers and UI jobs.
final class RollCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
}
