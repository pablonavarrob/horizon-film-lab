import Foundation

/// A deterministic, textured masked negative. Run in a private temporary
/// directory with Tests/benchmark.sh. No photographs or other tools required.
@main
struct FilmLabBenchmark {
    static func capture(width w: Int, height h: Int, frame: Int) -> [UInt16] {
        var rgb = [UInt16](repeating: 0, count: w * h * 3)
        let sine = (0..<w).map { sin(Double($0 + frame * 51) * 0.029) }
        let cosine = (0..<h).map { cos(Double($0) * 0.017) }
        var seed = UInt64(1971 + frame)
        for y in 0..<h {
            for x in 0..<w {
                let index = (y * w + x) * 3
                let border = x < w / 20 || x >= w - w / 20 || y < h / 20 || y >= h - h / 20
                seed = seed &* 6364136223846793005 &+ 1
                let noise = Double(seed >> 48) / 65535.0 - 0.5
                let wave = sine[x] * cosine[y] + noise * 0.08
                let t = border ? 1 + noise * 0.01 : 0.34 + 0.26 * wave
                rgb[index] = UInt16(37500 * t)
                rgb[index + 1] = UInt16(23900 * t * (border ? 1 : 1 + 0.12 * cosine[y]))
                rgb[index + 2] = UInt16(12500 * t * (border ? 1 : 1 + 0.18 * sine[x]))
            }
        }
        return rgb
    }

    static func measure(_ label: String, runs: Int = 1, _ body: (Int) throws -> Void) rethrows {
        var samples: [Double] = []
        for i in 0..<runs {
            let start = DispatchTime.now()
            try autoreleasepool { try body(i) }
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6)
        }
        print(String(format: "BENCH %@ %.2f ms (median of %d)", label, samples.sorted()[runs / 2], runs))
    }

    /// Exercise the store and its JSON writes without any rendering. Run
    /// consecutive presses on the main actor, then wait for the final save.
    /// This is a burst test, independent of keyboard repeat rate.
    @MainActor
    private static func checkEditSaves(in folder: URL) throws {
        let workspace = Workspace(anyOf: folder)
        let store = RollStore()
        store.workspace = workspace
        store.frames = (0..<36).map {
            FrameItem(url: workspace.cache.appendingPathComponent("Frame \($0).ntg.tif"))
        }
        store.mutate(Array(store.frames.indices)) { $0.magenta = 3 }
        precondition(store.saveEdits())
        measure("edits.burst100", runs: 5) { run in
            let step = run.isMultiple(of: 2) ? 1 : -1
            for index in 0..<100 {
                store.bump(density: index % 6 < 3 ? step : -step)
            }
            precondition(store.saveEdits())
        }
        let edits = try JSONDecoder().decode([String: Edit].self, from: Data(contentsOf: workspace.edits))
        precondition(edits.count == 36 && edits["Frame 0"]?.density == 2)
        precondition(store.frames.allSatisfy { edits[$0.name] == $0.edit })
        precondition(store.closeRoll())
    }

    #if ORIGINALS
    /// Reuse the five fixtures under 24 names to exceed the retention cap
    /// while keeping temporary disk usage below one gigabyte.
    private static func checkRetention(captures: URL, reference: URL, roll: Workspace) throws {
        let fm = FileManager.default
        try Invert.run(dir: captures, layout: .rgb1, perFrameBase: true, out: reference)
        try fm.createDirectory(at: roll.captures, withIntermediateDirectories: true)
        for i in 0..<24 {
            let file = captures.appendingPathComponent("scan\(i % 5).tif")
            try fm.linkItem(at: file, to: roll.captures.appendingPathComponent("scan\(i).tif"))
        }
        let prepared = try Invert.run(dir: roll.captures, layout: .rgb1, perFrameBase: true,
            out: roll.cache, cacheMasters: false, preparePreviews: true)
        let retained = prepared.values.compactMap(\.full)
        let bytes = retained.reduce(0) { $0 + $1.rgb.count * 2 }
        let limit = min(1536 << 20, Int(ProcessInfo.processInfo.physicalMemory / 12))
        precondition(bytes <= limit && bytes + 4500 * 3000 * 6 > limit)
        let files = try fm.contentsOfDirectory(atPath: roll.root.path)
        precondition(prepared.count == 24 && files == ["session.json"])
        let saved = Invert.loadSession(beside: roll.cache)!
        let sources = try FrameSource.originals(in: roll.captures, session: saved, prepared: prepared)
        let geometry = RollGeometry(saved)
        let missing = sources.filter { prepared[$0.name]?.full == nil }
        precondition(!missing.isEmpty && missing.count + retained.count == 24)
        for source in missing {
            try autoreleasepool {
                let i = Int(source.name.dropFirst(4))!
                let url = reference.appendingPathComponent("scan\(i % 5).ntg.tif")
                let gate = geometry.statisticsGate(for: source.name)
                let rebuilt = try source.load(frame: gate)
                let cached = try Master.load(url, frame: gate)
                precondition(rebuilt.planes == cached.planes && rebuilt.ends == cached.ends)
            }
        }
        print("BENCH \(prepared.count) previews, \(retained.count) full frames retained · \(bytes) of \(limit) bytes")
        print("BENCH \(missing.count) reconstructed frames matched the cached samples and measurements")
        print("BENCH Only session.json was written to the originals workspace")
    }
    #endif

    @MainActor static func main() throws {
        setbuf(stdout, nil)
        var args = Array(CommandLine.arguments.dropFirst())
        #if ORIGINALS
        let memory = args.last == "--memory"
        if memory { args.removeLast() }
        #endif
        guard args.count == 4, let w = Int(args[1]), let h = Int(args[2]), let count = Int(args[3]),
              (128...12000).contains(w), (128...12000).contains(h), (1...36).contains(count) else {
            fail("Use a width and height of 128 to 12000 pixels and 1 to 36 frames.")
        }
        let root = URL(fileURLWithPath: args[0], isDirectory: true)
        let captures = root.appendingPathComponent("captures")
        let cache = root.appendingPathComponent("disk/cache")
        let fm = FileManager.default
        try fm.createDirectory(at: captures, withIntermediateDirectories: true)
        print("BENCH \(count) × \(w)×\(h) 16-bit RGB TIFF · \(ProcessInfo.processInfo.activeProcessorCount) cores")
        for i in 0..<count {
            let url = captures.appendingPathComponent("scan\(i).tif")
            try autoreleasepool {
                try Invert.writeMaster(capture(width: w, height: h, frame: i), w: w, h: h, to: url)
            }
        }
        #if ORIGINALS
        if memory {
            guard (w, h, count) == (4500, 3000, 5) else { fail("Use --memory without custom dimensions.") }
            try checkRetention(captures: captures, reference: cache,
                               roll: Workspace(anyOf: root.appendingPathComponent("memory-roll")))
            return
        }
        #endif
        try measure("import.disk", runs: 3) { _ in
            try Invert.run(dir: captures, layout: .rgb1, perFrameBase: true, out: cache, forceRebuild: true)
        }
        let url = cache.appendingPathComponent("scan0.ntg.tif")
        let session = Invert.loadSession(beside: cache)!
        let gate = Invert.Border.gate(of: session.frameBorders)
        let frame = FrameItem(url: url)
        let term = Master.Terminator(icc: nil, lut: nil, mono: false)
        let mono = Master.Terminator(icc: nil, lut: nil, mono: true)
        var edit = Edit()
        edit.cyan = 2
        edit.gradation = 1
        edit.high = .soft
        var check = 0
        let preview = try Master.load(url, maxEdge: FrameItem.previewEdge, frame: gate)
        try measure("preview.load", runs: 7) { _ in
            let m = try Master.load(url, maxEdge: FrameItem.previewEdge, frame: gate)
            check += Int(m.planes[0][0])
        }
        try measure("preview.edit", runs: 21) { i in
            var varied = edit
            varied.density = i - 10
            check += try preview.cgImage(varied, bits: 8, term).width
        }
        let full = try Master.load(url, frame: gate)
        measure("render.colour", runs: 5) { i in
            check += Int(full.render16(edit, term)[i])
        }
        measure("render.monochrome", runs: 5) { i in
            check += Int(full.render16(edit, mono)[i])
        }
        for turns in [0, 1] {
            edit.quarterTurns = turns
            try measure("export.both.turns_\(turns)", runs: 3) { i in
                try frame.export(edit, frame: session.frameBorders["scan0"], gate: gate,
                                 to: root, tiff: true, jpeg: true, cropToFrame: true,
                                 term: term, outputStem: "export-\(turns)-\(i)")
            }
        }
        print("BENCH check \(check)")

        #if ORIGINALS
        // These two measurements include the same preview preparation work
        // that the editor requests when creating a roll.
        try measure("import.disk+previews", runs: 3) { _ in
            let prepared = try Invert.run(dir: captures, layout: .rgb1, perFrameBase: true,
                out: cache, forceRebuild: true, cacheMasters: true, preparePreviews: true)
            precondition(prepared.count == count && prepared["scan0"]?.preview.planes == preview.planes)
        }
        let sourceCache = root.appendingPathComponent("originals/cache")
        var prepared: [String: PreparedFrame] = [:]
        try measure("import.originals+previews", runs: 3) { _ in
            prepared.removeAll()
            prepared = try Invert.run(dir: captures, layout: .rgb1, perFrameBase: true,
                                      out: sourceCache, forceRebuild: true,
                                      cacheMasters: false, preparePreviews: true)
        }
        precondition(!fm.fileExists(atPath: sourceCache.path))
        let recipe = Invert.loadSession(beside: sourceCache)!
        let warm = try FrameSource.originals(in: captures, session: recipe, prepared: prepared)[0]
        let cold = try FrameSource.originals(in: captures, session: recipe)[0]
        let retained = prepared.values.compactMap { $0.full }.count
        print("BENCH originals retained \(retained)/\(count) frames in memory")
        let reopenedPreview = try cold.load(maxEdge: Master.previewEdge, frame: gate)
        precondition(reopenedPreview.planes == preview.planes && reopenedPreview.ends == preview.ends)
        try measure("preview.originals.reopened", runs: 7) { _ in
            let m = try cold.load(maxEdge: Master.previewEdge, frame: gate)
            check += Int(m.planes[0][0])
        }
        let warmMaster = try warm.load(frame: gate)
        let reopened = try cold.load(frame: gate)
        precondition(warmMaster.planes == full.planes && reopened.planes == full.planes)
        for (mode, input) in [("warm", warm), ("reopened", cold)] {
            try measure("export.originals.\(mode)", runs: 3) { i in
                try input.export(edit, frame: recipe.frameBorders["scan0"], gate: gate, to: root,
                                 tiff: true, jpeg: true, cropToFrame: true,
                                 term: term, outputStem: "source-\(mode)-\(i)")
            }
            for ext in ["tif", "jpg"] {
                let reference = root.appendingPathComponent("export-1-0." + ext)
                let result = root.appendingPathComponent("source-\(mode)-0." + ext)
                precondition(fm.contentsEqual(atPath: reference.path, andPath: result.path))
            }
        }
        print("BENCH originals and cached outputs matched")
        #endif
        try checkEditSaves(in: root.appendingPathComponent("edits"))
    }
}
