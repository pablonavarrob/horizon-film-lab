import Foundation
import os

extension Invert {
    private struct Job {
        let files: [URL]
        let stem: String

        func hasValidMaster(in cache: URL) -> Bool {
            let master = cache.appendingPathComponent(stem + ".ntg.tif")
            guard let source = imageSize(files[0]), let cached = CacheManifest.masterSize(master) else { return false }
            return source.w == cached.w && source.h == cached.h
        }
    }

    /// All result bookkeeping is serialized. Decode, measurement, rendering
    /// and the atomic TIFF write run outside the lock on disjoint frames.
    private struct Batch: Sendable {
        var session: Session
        var manifest: CacheManifest
        var bases: [String: [Double]]
        var prepared: [String: PreparedFrame] = [:]
        var samples: [String: CarrierMask.Sample] = [:]
        var failure: Error?
        var cursor = 0
        var done = 0
        var remainingBytes: Int

        mutating func next(in jobs: [Job]) -> Job? {
            guard failure == nil, cursor < jobs.count else { return nil }
            defer { cursor += 1 }
            return jobs[cursor]
        }

        mutating func record(_ result: Result, stem: String, preview: CineonSamples?,
                             cache: Bool, checkpoint: URL?) throws {
            if let preview, let image = result.image {
                let bytes = image.rgb.count * MemoryLayout<UInt16>.stride
                let retain = bytes <= remainingBytes
                if retain { remainingBytes -= bytes }
                prepared[stem] = PreparedFrame(preview: preview, full: retain ? image : nil)
            }
            session.frameBorders[stem] = result.border
            session.frameSizes[stem] = result.size
            if let sample = result.sample { samples[stem] = sample }
            if !cache { bases[stem] = result.base }
            manifest.completed.append(stem)
            if let checkpoint {
                try RollPersistence.write(session, to: sessionURL(beside: checkpoint), backup: false)
                try manifest.write(cache: checkpoint)
            }
            done += 1
        }
    }

    /// The disk and source-backed workflows share grouping, calibration and
    /// quantization. The only difference is where the result is committed.
    @discardableResult
    static func run(dir: URL, layout: Layout, perFrameBase: Bool, out: URL,
                    only: Set<String>? = nil, forceRebuild: Bool = false,
                    useBorder: Bool = true, lcc: [URL]? = nil, debugBorder: Bool = false,
                    monochrome: Bool = false,
                    carrierMaskEnabled carrierOverride: Bool? = nil,
                    cacheMasters cacheOverride: Bool? = nil, preparePreviews: Bool = false,
                    cancellation: (@Sendable () -> Bool)? = nil,
                    progress: (@Sendable (String) -> Void)? = nil) throws -> [String: PreparedFrame] {
        let all = try CaptureDecoder.files(in: dir)
        let grouped = try plannedCaptures(all.filter { !isLCC($0) }, layout: layout)
        let frames = grouped.frames.map { Job(files: $0, stem: captureStem($0)) }
        let stems = frames.map(\.stem)
        if let only, !only.isSubset(of: Set(stems)) { throw Err("Requested frame is not in this roll") }
        let previous = loadSession(beside: out)
        let cache = cacheOverride ?? previous?.pendingCacheMasters ?? previous?.cacheMasters ?? true
        let carrier = carrierOverride ?? previous?.pendingCarrierMaskEnabled
            ?? previous?.carrierMaskEnabled ?? true
        let carrierChanged = previous?.pendingCarrierMaskEnabled != nil
            || (previous.map { $0.carrierMaskEnabled != carrier } ?? false)
        if only != nil, carrierChanged || previous?.hasPendingChanges == true {
            throw Err("Re-invert the whole roll before rebuilding one frame")
        }
        if cancellation?() == true { throw Err("Inversion cancelled") }

        let selected = lcc ?? previous?.pendingFlatFields?.map { URL(fileURLWithPath: $0) } ?? []
        // Directory enumeration can spell the same folder differently from
        // a user-selected path. Preserve the filename used for RGB grouping.
        let flatFiles = (selected.isEmpty ? all.filter(isLCC) : selected)
            .map { $0.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent($0.lastPathComponent) }
            .sorted { $0.path < $1.path }
        let localFolder = dir.resolvingSymlinksInPath().path
        let localNames = Set(all.map(\.lastPathComponent))
        let external = flatFiles.filter {
            $0.deletingLastPathComponent().path != localFolder || !localNames.contains($0.lastPathComponent)
        }
        let flatStamp = try CacheManifest.stamp(external)
        let sourceStamp = try CacheManifest.stamp(all)
        func settingsStamp(_ reference: String) -> String {
            [layout.rawValue, String(perFrameBase), String(useBorder), reference].joined(separator: "|")
        }
        let settings = settingsStamp(flatStamp)
        let old = previous?.sourceRecipe?.manifest ?? CacheManifest.read(cache: out)
        // All local flats are in the source stamp, including unselected ones.
        // Changing the subset must invalidate the saved measurement too.
        let reusable: Bool
        if let previous, let old {
            reusable = previous.cacheMasters == cache && old.matchesSession(previous)
                && previous.lcc.sorted() == flatFiles.map(\.path)
                && old.version == CacheManifest.version && old.sourceStamp == sourceStamp
                && old.settingsStamp == settings && old.layout == layout.rawValue
                && old.perFrameBase == perFrameBase && old.useBorder == useBorder
                && old.hasValidProgress && Set(old.expected) == Set(stems)
                && (cache || previous.sourceRecipe?.isComplete(for: Set(stems)) == true)
        } else {
            reusable = false
        }

        var manifest = CacheManifest(sourceStamp: sourceStamp, settingsStamp: settings,
                                     layout: layout.rawValue, perFrameBase: perFrameBase,
                                     useBorder: useBorder, externalSources: external.map(\.path),
                                     externalSourceStamp: flatStamp, expected: stems, completed: [])
        if reusable, let old { manifest = old }
        let complete = Set(manifest.completed)
        let rebuildAll = forceRebuild || carrierChanged || !reusable
        let jobs = frames.filter { job in
            if rebuildAll { return true }
            if let only { return only.contains(job.stem) }
            return !complete.contains(job.stem) || (cache && !job.hasValidMaster(in: out))
        }
        var session = reusable ? previous ?? Session() : Session()
        session.layout = layout.rawValue
        session.perFrameBase = perFrameBase
        session.useBorder = useBorder
        session.monochrome = monochrome
        session.pendingLayout = nil
        session.pendingCacheMasters = nil
        session.pendingFlatFields = nil
        session.carrierMaskEnabled = previous?.carrierMaskEnabled ?? false
        session.pendingCarrierMaskEnabled = carrierChanged || carrier ? carrier : nil

        if jobs.isEmpty {
            if cache, !manifest.finalized, complete.isSuperset(of: Set(stems)) {
                manifest.finalized = true
                try manifest.write(cache: out)
            }
            if previous?.monochrome != monochrome || previous?.hasPendingChanges == true {
                session.pendingCarrierMaskEnabled = nil
                try RollPersistence.write(session, to: sessionURL(beside: out), backup: false)
            }
            progress?("Roll ready · \(stems.count) frames")
            return [:]
        }

        let pending = Set(jobs.map(\.stem))
        manifest.completed.removeAll { pending.contains($0) }
        manifest.finalized = false
        let grouping = grouped.byOrder ? " · alphanumeric R, G, B" : ""
        progress?("\(frames.count) frames · \(layout.rawValue)\(grouping)")
        var field = FlatField(files: flatFiles, layout: layout)
        if let first = frames.first, let size = imageSize(first.files[0]), let reference = field {
            do {
                _ = try reference.response(width: size.w, height: size.h)
                progress?("Flat field applied from \(flatFiles.count) capture(s)")
            } catch let mismatch as FlatField.AspectMismatch {
                // An app-wide reference from a different setup must not prevent import.
                let message = "Flat field skipped. \(mismatch.localizedDescription)"
                print(message)
                progress?(message)
                field = nil
                // An ignored app-wide reference is not part of this roll.
                manifest.externalSources = []
                manifest.externalSourceStamp = ""
                manifest.settingsStamp = settingsStamp("")
            }
        }
        session.lcc = field?.files.map(\.path) ?? []
        session.inversionID = UUID()
        manifest.inversionID = session.inversionID
        manifest.flatFields = session.lcc

        // The normal per-frame recipe uses the full-resolution measurement
        // below. Only the optional pooled recipe needs a separate sample pass.
        let flat = field
        let pooled = perFrameBase ? nil : try pooledBase(frames, layout: layout, flat: flat,
                                                        useBorder: useBorder, cancellation: cancellation)
        if cancellation?() == true { throw Err("Inversion cancelled") }
        if cache {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try manifest.write(cache: out)
        }
        let workers = workerCount(for: jobs)
        let storage = cache ? "TIFF cache" : "originals"
        print("Inverting \(jobs.count) frames · \(workers) workers · \(storage)")
        let budget = cache ? 0 : min(Int(ProcessInfo.processInfo.physicalMemory / 12), 1536 << 20)
        let batch = OSAllocatedUnfairLock(initialState: Batch(session: session, manifest: manifest,
            bases: session.sourceRecipe?.bases ?? [:], remainingBytes: budget))
        let collectCarrier = carrier && frames.count >= 3
        // Keep the applied session intact on a storage, calibration or layout
        // change. The unfinished disk manifest still prevents a partial export.
        let checkpoint = cache && (previous == nil || reusable) ? out : nil
        let debugDir = debugBorder ? out.deletingLastPathComponent().appendingPathComponent("debug") : nil
        if let debugDir { try FileManager.default.createDirectory(at: debugDir, withIntermediateDirectories: true) }

        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while cancellation?() != true, let job = batch.withLock({ $0.next(in: jobs) }) {
                do {
                    try autoreleasepool {
                        let result = try invert(job, layout: layout, flat: flat, pooled: pooled,
                                                useBorder: useBorder, carrier: collectCarrier,
                                                encodeImage: cache || preparePreviews,
                                                debugDir: debugDir, cancellation: cancellation)
                        if cancellation?() == true { throw Err("Inversion cancelled") }
                        if cache, let image = result.image {
                            try writeMaster(image.rgb, w: image.width, h: image.height,
                                            to: out.appendingPathComponent(job.stem + ".ntg.tif"))
                        }
                        let preview = preparePreviews ? result.image?.preview() : nil
                        try batch.withLock { work in
                            try work.record(result, stem: job.stem, preview: preview,
                                            cache: cache, checkpoint: checkpoint)
                            progress?("inverting \(work.done)/\(jobs.count) — \(job.stem)")
                        }
                    }
                } catch {
                    batch.withLock { if $0.failure == nil { $0.failure = error } }
                    return
                }
            }
        }

        let work = batch.withLock { $0 }
        if let failure = work.failure { throw failure }
        if cancellation?() == true { throw Err("Inversion cancelled") }
        session = work.session
        manifest = work.manifest
        if !collectCarrier {
            session.carrierBorders = [:]
        } else if jobs.count == frames.count {
            session.carrierBorders = CarrierMask.borders(samples: work.samples, detected: session.frameBorders)
        } else if previous?.frameBorders != session.frameBorders || old?.finalized != true {
            // Reuse the saved consensus on an unchanged selected-frame re-run.
            session.carrierBorders = try analyzeCarrier(dir: dir, layout: layout, out: out,
                persist: false, cancellation: cancellation, progress: progress, recipe: session)
        }

        if cancellation?() == true { throw Err("Inversion cancelled") }
        guard manifest.matchesSources(try CaptureDecoder.files(in: dir)) else {
            throw Err("Captures changed during inversion. Re-invert the whole roll.")
        }
        manifest.finalized = Set(manifest.completed).isSuperset(of: Set(stems))
        guard manifest.finalized else { throw Err("Incomplete inversion. Re-invert the whole roll.") }
        session.carrierMaskEnabled = carrier
        session.pendingCarrierMaskEnabled = nil
        session.sourceRecipe = cache ? nil : SourceRecipe(manifest: manifest, bases: work.bases)
        if cache { try manifest.write(cache: out) }
        try RollPersistence.write(session, to: sessionURL(beside: out), backup: false)
        return work.prepared
    }

    private static func workerCount(for jobs: [Job]) -> Int {
        let raw = jobs.contains { $0.files.contains(where: CaptureDecoder.isRAW) }
        let pixels = jobs.compactMap { imageSize($0.files[0]) }.map { $0.w * $0.h }.max() ?? 0
        let estimate = raw ? pixels * 48 + (256 << 20) : pixels * 28 + (128 << 20)
        let budget = Int(ProcessInfo.processInfo.physicalMemory / 3) / max(800 << 20, estimate)
        let requested = ProcessInfo.processInfo.environment["HORIZON_LANES"].flatMap(Int.init)
        return max(1, min(jobs.count, requested ?? min(raw ? 2 : 4, budget)))
    }

    private static func pooledBase(_ frames: [Job], layout: Layout, flat: FlatField?,
                                   useBorder: Bool, cancellation: (() -> Bool)?) throws -> [Double] {
        let count = min(frames.count, 6)
        var bases: [[Double]] = []
        for i in 0..<count {
            if cancellation?() == true { throw Err("Inversion cancelled") }
            let index = count == 1 ? 0 : Int((Double(i * (frames.count - 1)) / Double(count - 1)).rounded())
            var (pixels, w, h) = try frame(frames[index].files, layout: layout, cancellation: cancellation)
            let response = try flat?.response(width: w, height: h)
            guard w >= 2, h >= 2 else { throw Err("Capture too small for a pooled base") }
            var (half, hw, hh) = halve(pixels, w, h)
            densityInPlace(&half, dark: nil, response: response.map { halve($0, w, h).p })
            var border = Border()
            if useBorder {
                densityInPlace(&pixels, dark: nil, response: response)
                border = detectEdges(pixels, w: w, h: h)
            }
            let base = estimateBase(half, w: hw, h: hh, border: halveBorder(border), clipAt: maxCodeD)
                ?? estimateBase(half, floor: flat == nil ? 0 : 0.08)
            bases.append(base)
        }
        return (0..<3).map { c in median(bases.map { Float($0[c]) }) }
    }

    private struct Result {
        let border: Border
        let base: [Double]
        let sample: CarrierMask.Sample?
        let size: FrameSize
        let image: CineonImage?
    }

    private static func invert(_ job: Job, layout: Layout, flat: FlatField?, pooled: [Double]?,
                               useBorder: Bool, carrier: Bool, encodeImage: Bool, debugDir: URL?,
                               cancellation: (() -> Bool)?) throws -> Result {
        var (pixels, w, h) = try frame(job.files, layout: layout, cancellation: cancellation)
        let response = try flat?.response(width: w, height: h)
        densityInPlace(&pixels, dark: nil, response: response)
        if cancellation?() == true { throw Err("Inversion cancelled") }
        let border = useBorder ? detectEdges(pixels, w: w, h: h) : Border()
        let sample = carrier ? CarrierMask.sample(pixels, w: w, h: h) : nil
        let base = pooled ?? estimateBase(pixels, w: w, h: h, border: border, clipAt: maxCodeD)
            ?? estimateBase(pixels, floor: flat == nil ? 0 : 0.08)
        if cancellation?() == true { throw Err("Inversion cancelled") }
        if let debugDir {
            writeBorderDebug(pixels, w: w, h: h, base: base, border: border, clipAt: maxCodeD,
                             to: debugDir.appendingPathComponent(job.stem + ".border.jpg"))
        }
        return Result(border: border, base: base, sample: sample,
                      size: FrameSize(width: w, height: h),
                      image: encodeImage ? encode(&pixels, w: w, h: h, base: base) : nil)
    }
}
