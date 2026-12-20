import Foundation

/// The small, persistent part of a roll that has no TIFF cache. The manifest
/// and measured film bases commit atomically with the borders in session.json.
struct SourceRecipe: Codable, Sendable {
    let manifest: CacheManifest
    let bases: [String: [Double]]

    func isComplete(for names: Set<String>) -> Bool {
        Set(bases.keys) == names && bases.values.allSatisfy {
            $0.count == 3 && $0.allSatisfy(\.isFinite)
        }
    }
}

/// Import can pass previews straight to the editor, even for a disk-cached
/// roll. Full resolution is retained only within the in-memory roll budget.
struct PreparedFrame: Sendable {
    let preview: CineonSamples
    let full: CineonImage?
}

struct FrameSource: Sendable {
    let name: String
    let url: URL
    private let capture: Capture?

    init(master url: URL) {
        self.url = url
        name = FrameItem.stem(of: url)
        capture = nil
    }

    private init(capture: Capture) {
        url = capture.files[0]
        name = Invert.captureStem(capture.files)
        self.capture = capture
    }

    private struct Capture: Sendable {
        let files: [URL]
        let layout: Invert.Layout
        let base: [Double]
        let flat: FlatField?
        let stamp: String
        let full: CineonImage?

        func validate() throws {
            guard (try? CacheManifest.stamp(files + (flat?.files ?? []))) == stamp else {
                throw Err("Originals or flat field changed for \(files[0].lastPathComponent). Re-invert the whole roll.")
            }
        }

        func image() throws -> CineonImage {
            try validate()
            if let full { return full }
            if flat == nil, files.count == 1, !CaptureDecoder.isRAW(files[0]) {
                let result = try BitmapCapture(files[0]).inverted(mono: layout == .mono1, base: base)
                try validate()
                return result
            }
            var (p, w, h) = try Invert.frame(files, layout: layout)
            let response = try flat?.response(width: w, height: h)
            Invert.densityInPlace(&p, dark: nil, response: response)
            let result = Invert.encode(&p, w: w, h: h, base: base)
            try validate()
            return result
        }
    }

    /// Replacing a single frame must not grow the roll's retention budget.
    var retainedSampleCount: Int { capture?.full?.rgb.count ?? 0 }

    func validate() throws {
        if let capture { try capture.validate() }
        else if CacheManifest.masterSize(url) == nil {
            throw Err("Missing or invalid master for \(name). Re-invert the whole roll.")
        }
    }

    func load(maxEdge: Int? = nil, frame: Invert.Border?, crop: Invert.Border? = nil) throws -> Master {
        if let capture {
            return try capture.image().master(url: url, maxEdge: maxEdge, frame: frame, crop: crop)
        }
        return try Master.load(url, maxEdge: maxEdge, frame: frame, crop: crop)
    }

    static func cached(in dir: URL) -> [FrameSource] {
        // Once a manifest exists, its frame list is authoritative. Extra
        // masters left by a previous grouping are not part of this roll.
        if let manifest = CacheManifest.read(cache: dir) {
            return manifest.expected.sorted().map {
                FrameSource(master: dir.appendingPathComponent($0 + ".ntg.tif"))
            }
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir,
                        includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return files.filter { url in
            let name = url.lastPathComponent
            return name.hasSuffix(".ntg.tif") || name.hasSuffix("_cineon.tif")
                || name.hasSuffix("_cineon.tiff")
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
        .map(FrameSource.init(master:))
    }

    /// Recreate the ordered frame list from verified originals. Never fall
    /// back to a TIFF from a previous run after switching storage modes.
    static func originals(in dir: URL, session: Invert.Session,
                          prepared: [String: PreparedFrame] = [:]) throws -> [FrameSource] {
        guard let recipe = session.sourceRecipe,
              let layout = Invert.Layout(rawValue: session.layout) else {
            throw Err("This roll has no saved capture recipe")
        }
        let all = try CaptureDecoder.files(in: dir)
        let flats = session.lcc.map { URL(fileURLWithPath: $0) }
        let manifest = recipe.manifest
        guard manifest.matchesSources(all), manifest.matchesSession(session),
              manifest.isCommitted, recipe.isComplete(for: Set(manifest.expected)) else {
            throw Err("Originals or roll settings changed. Re-invert the whole roll.")
        }
        let flat = FlatField(files: flats, layout: layout)
        let groups = try Invert.plannedCaptures(all.filter { !Invert.isLCC($0) }, layout: layout).frames
        guard groups.count == manifest.expected.count else { throw Err("The frame count has changed") }
        return try groups.map { files in
            let name = Invert.captureStem(files)
            guard let base = recipe.bases[name] else { throw Err("Missing film base for \(name)") }
            let stamp = try CacheManifest.stamp(files + flats)
            return FrameSource(capture: Capture(files: files, layout: layout, base: base,
                                                flat: flat, stamp: stamp, full: prepared[name]?.full))
        }.sorted { $0.name < $1.name }
    }
}
