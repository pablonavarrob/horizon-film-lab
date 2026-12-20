import Foundation
import ImageIO

/// Commit record for the rebuildable inverted masters. A master is only marked
/// complete after its TIFF has been atomically renamed into the cache.
struct CacheManifest: Codable {
    enum State: String { case absent, complete, incomplete, stale }

    static let version = 4
    var version = Self.version
    var sourceStamp: String
    var settingsStamp: String
    var layout: String
    var perFrameBase: Bool
    var useBorder: Bool
    var externalSources: [String]
    var externalSourceStamp: String
    var expected: [String]
    var completed: [String]
    var finalized = false
    // Both are absent on legacy v4 caches. New sessions and manifests must
    // describe the same inversion even if a save stopped between the two files.
    var inversionID: UUID?
    var flatFields: [String]?

    static func url(cache: URL) -> URL {
        cache.appendingPathComponent("manifest.json")
    }

    static func read(cache: URL) -> CacheManifest? {
        guard let data = try? Data(contentsOf: url(cache: cache)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func write(cache: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url(cache: cache), options: .atomic)
    }

    /// A cheap change detector for local captures. Paths, byte counts, and file
    /// modification times are included so a changed source invalidates its cache.
    static func stamp(_ urls: [URL]) throws -> String {
        let fm = FileManager.default
        return try urls.sorted { $0.path < $1.path }.map { url in
            let a = try fm.attributesOfItem(atPath: url.path)
            let bytes = a[.size] as? NSNumber ?? 0
            let date = a[.modificationDate] as? Date ?? .distantPast
            return "\(url.standardizedFileURL.path)|\(bytes)|\(date.timeIntervalSince1970)"
        }.joined(separator: "\n")
    }

    func matchesSources(_ files: [URL]) -> Bool {
        let external = externalSources.map { URL(fileURLWithPath: $0) }
        return version == Self.version && (try? Self.stamp(files)) == sourceStamp
            && (try? Self.stamp(external)) == externalSourceStamp
    }

    func matchesSession(_ session: Invert.Session) -> Bool {
        session.inversionID == inversionID && session.layout == layout
            && session.perFrameBase == perFrameBase && session.useBorder == useBorder
            && (flatFields == nil || flatFields == session.lcc)
    }

    /// A partial checkpoint can be resumed if each frame occurs at most once.
    var hasValidProgress: Bool {
        let names = Set(expected), done = Set(completed)
        return !names.isEmpty && names.count == expected.count
            && done.count == completed.count && done.isSubset(of: names)
    }

    var isCommitted: Bool {
        finalized && hasValidProgress && completed.count == expected.count
    }

    /// Masters are written by Horizon as uncompressed RGB16. Reading just
    /// the TIFF properties also catches a replaced 8-bit preview.
    static func masterSize(_ url: URL) -> (w: Int, h: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyDepth] as? Int == 16,
              properties[kCGImagePropertyColorModel] as? String == kCGImagePropertyColorModelRGB as String,
              let w = properties[kCGImagePropertyPixelWidth] as? Int, w > 0,
              let h = properties[kCGImagePropertyPixelHeight] as? Int, h > 0 else { return nil }
        return (w, h)
    }

    /// Disk rolls allow offline work only when all captures are absent.
    /// A partially available or modified roll must be reconciled first.
    static func validateExport(captures: URL, cache: URL) throws {
        let fm = FileManager.default
        let sessionURL = Invert.sessionURL(beside: cache)
        guard fm.fileExists(atPath: sessionURL.path) || fm.fileExists(atPath: url(cache: cache).path)
        else { return } // Standalone legacy Cineon files.
        guard let session = Invert.loadSession(beside: cache) else {
            throw Err("Cannot read the roll session. Re-invert the whole roll.")
        }
        guard !session.hasPendingChanges else { throw Err("Re-invert the whole roll before exporting.") }
        let state = status(captures: captures, cache: cache, allowOffline: true)
        guard state == .complete else {
            throw Err("The roll is incomplete or its captures have changed. Re-invert the whole roll.")
        }
    }

    /// Source-backed rolls carry their own commit record in session.json.
    /// Any remaining TIFFs from an earlier disk cache are inactive.
    static func status(captures: URL, cache: URL, allowOffline: Bool = false) -> State {
        let fm = FileManager.default
        guard let files = try? CaptureDecoder.files(in: captures) else { return .absent }
        let session = Invert.loadSession(beside: cache)
        let offline = allowOffline && session?.sourceRecipe == nil && files.allSatisfy(Invert.isLCC)
        guard let manifest = session?.sourceRecipe?.manifest ?? read(cache: cache) else {
            // Older Frontier rolls can have session.json and no manifest. A
            // corrupt manifest or a modern session with a missing manifest
            // must never turn an interrupted rebuild into an offline roll.
            guard !fm.fileExists(atPath: url(cache: cache).path) else { return .stale }
            let sources = FrameSource.cached(in: cache)
            guard !sources.isEmpty else { return .absent }
            guard offline, session?.frameSizes.isEmpty != false,
                  session != nil || !fm.fileExists(atPath: Invert.sessionURL(beside: cache).path) else {
                return .stale
            }
            if let borders = session?.frameBorders, !borders.isEmpty,
               Set(borders.keys) != Set(sources.map(\.name)) { return .incomplete }
            return sources.allSatisfy { masterSize($0.url) != nil } ? .complete : .incomplete
        }
        guard manifest.version == Self.version, offline || manifest.matchesSources(files) else { return .stale }
        guard let session else { return .incomplete }
        guard manifest.matchesSession(session) else { return .stale }
        let expected = Set(manifest.expected)
        guard manifest.isCommitted else { return .incomplete }
        if let recipe = session.sourceRecipe {
            return recipe.isComplete(for: expected) ? .complete : .incomplete
        }
        for stem in expected {
            let master = cache.appendingPathComponent(stem + ".ntg.tif")
            guard let size = masterSize(master) else { return .incomplete }
            if let recorded = session.frameSizes[stem],
               recorded.width != size.w || recorded.height != size.h { return .incomplete }
        }
        return .complete
    }
}
