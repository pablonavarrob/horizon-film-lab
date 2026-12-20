import AppKit
import ImageIO
import SwiftUI

@MainActor
struct SourceWorkflowTests {
    let root: URL

    init() throws {
        let parent = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HORIZON_TEST_TMP"]!)
        root = parent.appendingPathComponent("source-workflow", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func run() throws {
        try compareWithDisk()
        try flatFieldAndTriples()
        try flatFieldReuse()
        try pendingCalibration()
        try cancelledLayoutChange()
        try offlineCompatibility()
        testRollDraft()
        try importFolderChanges()
        try storageTransitions()
        try singleFrameRefresh()
        try interruptedCommit()
        try gatesByCaptureSize()
        try exportPreflight()
        try preserveEdits()
        try queuedEdits()
        print("Originals, preview, storage and recovery regression tests passed")
    }

    private func write(_ url: URL, _ w: Int, _ h: Int, seed: Int = 1) throws {
        var pixels = [UInt16](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 3
                let border = x < w / 24 || y < h / 24 || x >= w - w / 24 || y >= h - h / 24
                let v = border ? 40000 : 3000 + (x * 1013 + y * 697 + seed * 1031) % 27000
                pixels[i] = UInt16(v)
                pixels[i + 1] = UInt16(v / 2 + seed * 23)
                pixels[i + 2] = UInt16(v / 3)
            }
        }
        try Invert.writeMaster(pixels, w: w, h: h, to: url)
    }

    private func waitFor(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(15)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(condition(), "Preview or background job timed out")
    }

    /// Sample the actual SwiftUI surround with a loaded photograph. App
    /// appearance must never tint the white reference.
    private func checkWhiteSurround(_ store: RollStore) {
        precondition(store.focusMode && store.current?.image != nil)
        for scheme in [ColorScheme.light, .dark] {
            let view = PictureArea(store: store, compact: true)
                .frame(width: 256, height: 192)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            guard let image = renderer.cgImage else { preconditionFailure("No picture area") }
            let bitmap = NSBitmapImageRep(cgImage: image)
            func white(_ x: Int, _ y: Int) -> Bool {
                let pixel = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                return [pixel.redComponent, pixel.greenComponent, pixel.blueComponent, pixel.alphaComponent]
                    .allSatisfy { ($0 * 255).rounded() == 255 }
            }
            precondition(!white(128, 96), "The fixture photograph must be visible")
            precondition(white(6, 96) && white(249, 96) && white(128, 6) && white(128, 185),
                         "The frame surround must be opaque sRGB white")
        }
    }

    private func compareWithDisk() throws {
        let fm = FileManager.default
        let ws = Workspace(anyOf: root.appendingPathComponent("roll"))
        try fm.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        for i in 1...3 { try write(ws.captures.appendingPathComponent("frame\(i).tif"), 1471, 763, seed: i) }
        let disk = root.appendingPathComponent("reference/cache")
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: disk)
        let prepared = try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true,
            out: ws.cache, cacheMasters: false, preparePreviews: true)
        precondition(prepared.count == 3)
        let contents = try fm.contentsOfDirectory(atPath: ws.root.path)
        precondition(contents == ["session.json"], "No master, manifest or empty cache directory should be created")
        let session = Invert.loadSession(beside: ws.cache)!
        let reference = Invert.loadSession(beside: disk)!
        precondition(!session.cacheMasters && session.sourceRecipe?.bases.count == 3)
        precondition(session.frameBorders == reference.frameBorders)
        precondition(session.carrierBorders == reference.carrierBorders)
        precondition(CacheManifest.status(captures: ws.captures, cache: ws.cache) == .complete)
        let gate = Invert.Border.gate(of: session.frameBorders)
        let sources = try FrameSource.originals(in: ws.captures, session: session)
        let warm = try FrameSource.originals(in: ws.captures, session: session, prepared: prepared)
        let term = Master.Terminator(icc: nil, lut: nil, mono: false)
        for (i, source) in sources.enumerated() {
            let url = disk.appendingPathComponent(source.name + ".ntg.tif")
            let diskMaster = try Master.load(url, frame: gate)
            let full = try source.load(frame: gate)
            let retained = try warm[i].load(frame: gate)
            let preview = prepared[source.name]!.preview.measured(url: url, frame: gate)
            let reopened = try source.load(maxEdge: Master.previewEdge, frame: gate)
            let diskPreview = try Master.load(url, maxEdge: Master.previewEdge, frame: gate)
            precondition(diskMaster.planes == full.planes && retained.planes == full.planes)
            precondition(preview.planes == diskPreview.planes && reopened.planes == preview.planes)
            precondition(full.ends == preview.ends && full.ends == diskMaster.ends)
            let crop = Invert.Border(left: 11, top: 3, right: 17, bottom: 7)
            let cut = try source.load(frame: gate, crop: crop)
            let diskCut = try Master.load(url, frame: gate, crop: crop)
            precondition(cut.planes == diskCut.planes && cut.ends == preview.ends)
            var edit = Edit()
            edit.cyan = -4
            edit.density = 3
            edit.quarterTurns = i + 1
            let rendered = cut.render(edit, term)
            precondition(rendered.rgb == diskCut.render(edit, term).rgb)
        }

        let store = RollStore()
        let originalScopeMode = store.scopeMode, originalVisibility = store.showScopes
        defer { store.scopeMode = originalScopeMode; store.showScopes = originalVisibility }
        precondition(store.open(ws, prepared: prepared))
        store.showScopes = true
        store.scopeMode = .histogram
        waitFor { store.frames.allSatisfy { $0.image != nil } && store.current?.scopes != nil }
        precondition(store.frames.dropFirst().allSatisfy { $0.scopes == nil && $0.parade == nil })
        let originalImage = store.current!.image
        store.scopeMode = .parade
        waitFor { store.current?.parade != nil }
        precondition(store.current!.image === originalImage)
        let rgba = store.current!.parade!.image.dataProvider!.data! as Data
        var translucent = false
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = rgba[i + 3]
            if alpha > 0 && alpha < 255 { translucent = true }
            precondition(max(rgba[i], rgba[i + 1], rgba[i + 2]) <= alpha,
                         "The parade requires premultiplied RGBA")
        }
        precondition(translucent, "The test must include sparse parade bins")
        store.toggleFocus()
        precondition(store.focusMode && store.current!.instrument == nil && store.current!.parade == nil)
        store.select(1)
        precondition(store.current!.instrument == nil && store.current!.image != nil)
        checkWhiteSurround(store)
        store.toggleFocus()
        precondition(!store.focusMode && store.current!.instrument == .parade)
        waitFor { store.current?.parade != nil }
        precondition(store.frames[0].parade == nil)
        store.bump(cyan: 2)
        store.rotate()
        store.showBefore = true
        store.showBefore = false
        waitFor { store.current!.image!.height > store.current!.image!.width }
        let last = store.current!.edit
        let expected = try prepared[store.current!.name]!.preview.measured(url: store.current!.url,
            frame: store.current!.statsGate).cgImage(last, bits: 8)
        let actualBytes = store.current!.image!.dataProvider!.data! as Data
        precondition(actualBytes == expected.dataProvider!.data! as Data, "A stale render won the edit race")
        precondition(store.closeRoll())
        store.accept(ws.captures)
        precondition(!store.cacheMasters && store.frames.count == 3 && store.frames[1].edit == last)
        precondition(store.canExport)
        store.stageInversion(layout: .rgb3, cacheMasters: true)
        precondition(store.requiresReinversion && !store.canExport)
        precondition(!store.canReinvertFrame && !store.canCorrectColour)
        precondition(Invert.loadSession(beside: ws.cache)?.layout == "rgb1")
        precondition(store.closeRoll() && store.open(ws))
        precondition(store.requiresReinversion && !store.canExport && store.captureMode == .rgb3)
        store.stageInversion(layout: .rgb1, cacheMasters: false)
        precondition(!store.requiresReinversion && store.canExport && store.canReinvertFrame)
        precondition(store.canCorrectColour)
        store.monochrome = true
        precondition(!store.canCorrectColour && store.canExport)
        store.monochrome = false
        store.toggleCarrierMask()
        precondition(store.requiresReinversion && !store.canExport)
        store.toggleCarrierMask()
        precondition(store.canExport)
        precondition(store.closeRoll())

        let savedBytes = try Data(contentsOf: ws.session)
        let cancel = RollCancellation()
        do {
            try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true,
                out: ws.cache, forceRebuild: true, cancellation: { cancel.isCancelled },
                progress: { if $0.hasPrefix("inverting ") { cancel.cancel() } })
            preconditionFailure("Cancelled run was committed")
        } catch { precondition(cancel.isCancelled) }
        let afterCancel = try Data(contentsOf: ws.session)
        precondition(savedBytes == afterCancel)
        let debug = try Invert.writeBorderDiagnostics(dir: ws.captures, layout: .rgb1,
            out: ws.cache, destination: ws.borderDebug)
        precondition(fm.fileExists(atPath: debug.preview.path))
        precondition(!fm.fileExists(atPath: ws.cache.path))
        try write(sources[0].url, 1471, 763, seed: 44)
        precondition(CacheManifest.status(captures: ws.captures, cache: ws.cache) == .stale)
        for source in [sources[0], warm[0]] {
            do {
                _ = try source.load(frame: gate)
                preconditionFailure("Changed originals must invalidate retained and reloaded frames")
            } catch { precondition(error.localizedDescription.contains("changed")) }
        }
    }

    private func flatFieldAndTriples() throws {
        let folder = root.appendingPathComponent("triples")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for size in [256, 384] {
            for (i, channel) in ["1R", "2G", "3B"].enumerated() {
                try write(folder.appendingPathComponent("scan\(size)_\(channel).tif"), size, size / 2, seed: i)
            }
        }
        var white = [UInt16](repeating: 50000, count: 128 * 64 * 3)
        white[0] = 0
        try Invert.writeMaster(white, w: 128, h: 64, to: folder.appendingPathComponent("flat.tif"))
        let cache = Workspace(anyOf: folder).cache
        for layout in [Invert.Layout.rgb3, .mono3] {
            let prepared = try Invert.run(dir: folder, layout: layout, perFrameBase: false, out: cache,
                useBorder: false, carrierMaskEnabled: false, cacheMasters: false, preparePreviews: true)
            let session = Invert.loadSession(beside: cache)!
            let sources = try FrameSource.originals(in: folder, session: session)
            precondition(sources.map(\.name) == ["scan256", "scan384"])
            for source in sources {
                let original = try source.load(frame: nil)
                precondition(original.planes == prepared[source.name]!.preview.planes)
            }
        }
        let broken = ["blank_R.tif", "blank_B.tif"].map { folder.appendingPathComponent($0) }
        do {
            _ = try Invert.flatGroups(broken, layout: .rgb3)
            preconditionFailure("An incomplete RGB flat must not be averaged as two white frames")
        } catch { precondition(error.localizedDescription.contains("Incomplete RGB")) }
        let whites = ["daylight.tif", "white.tif"].map { folder.appendingPathComponent($0) }
        let flatGroups = try Invert.flatGroups(whites, layout: .mono3)
        precondition(flatGroups == whites.map { [$0] })
        try write(folder.appendingPathComponent("scan512.tif"), 512, 256)
        do {
            _ = try Invert.group(RollStore.captures(in: folder), layout: .rgb3)
            preconditionFailure("Partial labelling must fail")
        } catch { precondition(error.localizedDescription.contains("Mixed")) }
    }

    private func flatFieldReuse() throws {
        let fm = FileManager.default
        let ws = Workspace(anyOf: root.appendingPathComponent("calibration"))
        try fm.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        let first = ws.captures.appendingPathComponent("flat-a.tif")
        let second = ws.captures.appendingPathComponent("flat-b.tif")
        try write(ws.captures.appendingPathComponent("scan.tif"), 210, 140)
        try write(second, 210, 140, seed: 4)
        try write(first, 210, 140, seed: 2)

        for cache in [true, false] {
            for selected in [[first], [second], []] {
                let prepared = try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true,
                    out: ws.cache, lcc: selected, cacheMasters: cache, preparePreviews: true)
                let session = Invert.loadSession(beside: ws.cache)!
                precondition(prepared["scan"] != nil, "Changing the chosen flat must rebuild the frame")
                let expected = selected.isEmpty ? [first, second] : selected
                precondition(session.lcc == expected.map { $0.resolvingSymlinksInPath().path })
                let manifest = session.sourceRecipe?.manifest ?? CacheManifest.read(cache: ws.cache)
                precondition(manifest?.externalSources.isEmpty == true)
                let again = try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true,
                    out: ws.cache, lcc: selected, cacheMasters: cache, preparePreviews: true)
                precondition(again.isEmpty, "Identical flat references should reuse the recipe")
            }
        }
        let mismatch = root.appendingPathComponent("unrelated.tif")
        try write(mismatch, 120, 120)
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache,
                       lcc: [mismatch], cacheMasters: false)
        let saved = Invert.loadSession(beside: ws.cache)!
        precondition(saved.lcc.isEmpty && saved.sourceRecipe?.manifest.externalSources.isEmpty == true)
        try fm.moveItem(at: mismatch, to: root.appendingPathComponent("unrelated-moved.tif"))
        try CacheManifest.validateExport(captures: ws.captures, cache: ws.cache)
        let inputs = try FrameSource.originals(in: ws.captures, session: saved)
        let master = try inputs[0].load(frame: nil)
        precondition(master.width == 210)
    }

    private func pendingCalibration() throws {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: "lccPaths")
        defer {
            if let before { defaults.set(before, forKey: "lccPaths") }
            else { defaults.removeObject(forKey: "lccPaths") }
        }
        let ws = Workspace(anyOf: root.appendingPathComponent("pending-calibration"))
        try FileManager.default.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        let flat = root.appendingPathComponent("custom-flat.tif")
        try write(flat, 256, 144)
        try write(ws.captures.appendingPathComponent("scan.tif"), 256, 144, seed: 3)
        let requested = [flat.resolvingSymlinksInPath().path]
        let store = RollStore()
        for cache in [true, false] {
            try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache,
                           cacheMasters: cache)
            precondition(store.open(ws) && store.canChangeFlatField)
            store.stageFlatField([flat])
            let pending = Invert.loadSession(beside: ws.cache)!
            precondition(pending.lcc.isEmpty && pending.pendingFlatFields == requested)
            precondition(store.flatFieldRequiresReinversion && !store.canExport && !store.canReinvertFrame)
            do {
                try CacheManifest.validateExport(captures: ws.captures, cache: ws.cache)
                preconditionFailure("Cannot export while the requested calibration differs from the applied one")
            } catch { precondition(error.localizedDescription.contains("whole roll")) }
            precondition(store.closeRoll() && store.open(ws))
            precondition(store.flatFieldRequiresReinversion && store.lccPaths == requested)
            store.clearLCC()
            precondition(!store.flatFieldRequiresReinversion && store.canExport)
            store.stageFlatField([flat])
            precondition(store.closeRoll())
            try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache)
            let committed = Invert.loadSession(beside: ws.cache)!
            precondition(committed.lcc == requested && !committed.hasPendingChanges)
            precondition(store.open(ws) && store.canExport && store.lccPaths == requested)
            store.clearLCC()
            precondition(Invert.loadSession(beside: ws.cache)?.pendingFlatFields == [])
            precondition(store.closeRoll())
            try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache)
            let automatic = Invert.loadSession(beside: ws.cache)!
            precondition(automatic.lcc.isEmpty && !automatic.hasPendingChanges)
        }
    }

    private func cancelledLayoutChange() throws {
        let ws = Workspace(anyOf: root.appendingPathComponent("regroup"))
        try FileManager.default.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        for name in ["R", "G", "B"] {
            try write(ws.captures.appendingPathComponent("negative_\(name).tif"), 312, 240)
        }
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache)
        var session = Invert.loadSession(beside: ws.cache)!
        session.pendingLayout = "rgb3"
        try RollPersistence.write(session, to: ws.session)
        let cancel = RollCancellation()
        do {
            try Invert.run(dir: ws.captures, layout: .rgb3, perFrameBase: true, out: ws.cache,
                cancellation: { cancel.isCancelled },
                progress: { if $0.hasPrefix("inverting ") { cancel.cancel() } })
            preconditionFailure("An interrupted layout change must stay pending")
        } catch { precondition(cancel.isCancelled) }
        let interrupted = Invert.loadSession(beside: ws.cache)!
        precondition(interrupted.layout == "rgb1" && interrupted.pendingLayout == "rgb3")
        precondition(CacheManifest.status(captures: ws.captures, cache: ws.cache) != .complete)
        try Invert.run(dir: ws.captures, layout: .rgb3, perFrameBase: true, out: ws.cache)
        let committed = Invert.loadSession(beside: ws.cache)!
        precondition(committed.layout == "rgb3" && !committed.hasPendingChanges)
        precondition(FrameSource.cached(in: ws.cache).map(\.name) == ["negative"])
        try CacheManifest.validateExport(captures: ws.captures, cache: ws.cache)
    }

    private func offlineCompatibility() throws {
        let ws = Workspace(anyOf: root.appendingPathComponent("legacy"))
        try FileManager.default.createDirectory(at: ws.captures.appendingPathComponent("Frontier/cache"),
                                                 withIntermediateDirectories: true)
        try write(ws.cache.appendingPathComponent("scan.ntg.tif"), 320, 220)
        func state() -> CacheManifest.State {
            CacheManifest.status(captures: ws.captures, cache: ws.cache, allowOffline: true)
        }
        precondition(ws.root.lastPathComponent == "Frontier" && state() == .complete)
        var legacy = Invert.Session(layout: "rgb1", frameBorders: ["scan": .init()])
        try RollPersistence.write(legacy, to: ws.session)
        try CacheManifest.validateExport(captures: ws.captures, cache: ws.cache)
        let store = RollStore()
        store.accept(ws.captures)
        precondition(store.canExport && store.frames.count == 1 && store.closeRoll())
        legacy.frameBorders["missing"] = .init()
        try RollPersistence.write(legacy, to: ws.session)
        precondition(state() == .incomplete)
        legacy.frameBorders["missing"] = nil
        legacy.frameSizes["scan"] = .init(width: 320, height: 220)
        try RollPersistence.write(legacy, to: ws.session)
        precondition(state() == .stale, "A modern session still needs its manifest")
        legacy.frameSizes = [:]
        try RollPersistence.write(legacy, to: ws.session)
        try Data("bad manifest".utf8).write(to: CacheManifest.url(cache: ws.cache))
        precondition(state() == .stale)
    }

    private func testRollDraft() {
        func draft(_ names: [String], settings: Bool = false) -> RollDraft {
            RollDraft(metadata: .init(), captures: names.map { root.appendingPathComponent($0) },
                      settings: settings, threeShot: true, monochrome: false,
                      monoFiles: false, cacheMasters: false)
        }
        for settings in [true, false] {
            let missing = draft(["img_R.tif", "img_B.tif", "other_G.tif"], settings: settings)
            precondition(missing.problem?.contains("Incomplete RGB") == true)
            missing.threeShot = false
            precondition(missing.problem == nil)
            let invalid = draft(["two.tif", "files.tif"], settings: settings)
            precondition(invalid.problem != nil)
        }
        let reference = RollDraft(metadata: .init(), captures: [root.appendingPathComponent("frame.tif")],
                                  settings: false, threeShot: false, monochrome: false,
                                  monoFiles: false, cacheMasters: false,
                                  flatFiles: [root.appendingPathComponent("missing-flat.tif")])
        precondition(reference.problem?.contains("missing-flat.tif") == true)
        reference.detectFlats = true
        precondition(reference.problem == nil && reference.appliedFlats.isEmpty)
        let duplicate = draft(["a.png", "A.tif"])
        duplicate.threeShot = false
        precondition(duplicate.problem?.contains("duplicate") == true)
        let explicit = draft(["test_3B.tif", "test_2G.tif", "test_1R.tif"])
        precondition(explicit.problem == nil && !explicit.summary.contains("filename order"))
        precondition(explicit.summary == "3 capture files → 1 frame")
        let single = draft(["one.tif"])
        single.threeShot = false
        precondition(single.summary == "1 capture file → 1 frame")
        let ordered = draft(["001.tif", "002.tif", "003.tif"])
        precondition(ordered.problem == nil && ordered.summary.contains("filename order"))
        precondition(draft([]).problem != nil && draft([], settings: true).problem == nil)
    }

    private func importFolderChanges() throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("import-draft", isDirectory: true)
        let workspace = Workspace(anyOf: folder)
        let scan = folder.appendingPathComponent("scan.tif")
        let metadata = RollMetadata(title: "Keep these entries", stock: "Gold 200")
        func expectRefusal(_ captures: [URL]) {
            do {
                try RollStore.saveImportMetadata(metadata, in: workspace, expecting: captures)
                preconditionFailure("Import must recheck the displayed set before saving")
            } catch {
                precondition(!fm.fileExists(atPath: workspace.metadata.path))
            }
        }
        expectRefusal([scan])
        precondition(!fm.fileExists(atPath: folder.path))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(scan, 80, 60)
        let expected = RollStore.captures(in: folder)
        try write(folder.appendingPathComponent("extra.tif"), 80, 60)
        expectRefusal(expected)
        let current = RollStore.captures(in: folder)
        try RollStore.saveImportMetadata(metadata, in: workspace, expecting: current.reversed())
        let saved = try RollPersistence.loadMetadata(from: workspace.metadata)
        precondition(saved == metadata && !fm.fileExists(atPath: workspace.cache.path))
    }

    private func gatesByCaptureSize() throws {
        let first = Invert.Border(left: 48, right: 40)
        let second = Invert.Border(left: 31, right: 49)
        let small = Invert.Border(left: 4, right: 3)
        var session = Invert.Session(frameBorders: ["a": first, "b": second, "c": small],
                                     carrierBorders: ["c": .init(top: 9)], carrierMaskEnabled: true)
        let legacy = RollGeometry(session)
        precondition(legacy.statisticsGate(for: "c") == .init(left: 48, top: 9, right: 49))
        session.frameSizes = ["a": .init(width: 900, height: 600),
                              "b": .init(width: 900, height: 600),
                              "c": .init(width: 120, height: 80)]
        let encoded = try JSONEncoder().encode(session)
        let current = RollGeometry(try JSONDecoder().decode(Invert.Session.self, from: encoded))
        precondition(current.statisticsGate(for: "a") == .init(left: 48, right: 49))
        precondition(current.statisticsGate(for: "c") == .init(left: 4, top: 9, right: 3))
        precondition(current.frames["c"] == small)
    }

    private func storageTransitions() throws {
        let ws = Workspace(anyOf: root.appendingPathComponent("switch"))
        try FileManager.default.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        let capture = ws.captures.appendingPathComponent("scan.tif")
        try write(capture, 320, 240)
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache)
        let master = ws.cache.appendingPathComponent("scan.ntg.tif")
        let before = try Data(contentsOf: master)
        try write(capture, 330, 240)
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache, cacheMasters: false)
        let after = try Data(contentsOf: master)
        precondition(before == after, "Switching to originals must leave earlier cache files alone")
        let session = Invert.loadSession(beside: ws.cache)!
        let source = try FrameSource.originals(in: ws.captures, session: session)[0]
        let full = try source.load(frame: nil)
        precondition(full.width == 330, "Old TIFFs are inactive in Use originals mode")
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache, cacheMasters: true)
        precondition(Invert.loadSession(beside: ws.cache)?.cacheMasters == true)
        precondition(Invert.imageSize(master)?.w == 330)
        try write(master, 320, 240)
        precondition(CacheManifest.status(captures: ws.captures, cache: ws.cache) == .incomplete)
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache)
        precondition(Invert.imageSize(master)?.w == 330)
        precondition(CacheManifest.status(captures: ws.captures, cache: ws.cache) == .complete)
    }

    private func singleFrameRefresh() throws {
        let fm = FileManager.default
        let ws = Workspace(anyOf: root.appendingPathComponent("refresh"))
        try fm.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        for i in 1...3 {
            try write(ws.captures.appendingPathComponent("img\(i).tif"), 241, 163, seed: i)
        }
        let store = RollStore()
        for (disk, keepFull) in [(true, false), (false, true), (false, false)] {
            let prepared = try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true,
                out: ws.cache, forceRebuild: true, cacheMasters: disk, preparePreviews: keepFull)
            precondition(store.open(ws, prepared: prepared))
            waitFor { store.frames.allSatisfy { $0.image != nil } }
            store.select(1)
            store.bump(density: 3)
            store.showBefore = true
            let previous = store.frames
            let first = previous[0].image
            let budget = previous.map { $0.source.retainedSampleCount }
            precondition((budget[1] > 0) == keepFull)
            store.reinvert(selectedOnly: true)
            waitFor { !store.inverting && store.frames.allSatisfy { $0.image != nil } }
            precondition(store.frames[0] === previous[0] && store.frames[0].image === first)
            precondition(store.frames[2] === previous[2] && store.current !== previous[1])
            precondition(store.frames.map { $0.source.retainedSampleCount } == budget)
            precondition(store.selected == 1 && store.current?.edit.density == 3)
            precondition(store.current?.previewNeutral == true && !previous[1].previewNeutral)
            precondition(store.canUndo && store.canExport)
            store.showBefore = false
            store.undo()
            precondition(store.current?.edit.isNeutral == true && store.canRedo)
            precondition(store.closeRoll())
        }
    }

    /// A disk manifest and a session from two different runs may each be
    /// complete on their own. Their combination is never a valid roll.
    private func interruptedCommit() throws {
        let ws = Workspace(anyOf: root.appendingPathComponent("mixed-commit"))
        try FileManager.default.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        try write(ws.captures.appendingPathComponent("img.tif"), 241, 163)
        func rebuild() throws {
            try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache)
            precondition(CacheManifest.status(captures: ws.captures, cache: ws.cache) == .complete)
        }
        try rebuild()
        let first = try Data(contentsOf: ws.session)
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache, forceRebuild: true)
        try first.write(to: ws.session, options: .atomic)
        precondition(CacheManifest.status(captures: ws.captures, cache: ws.cache) == .stale)
        try rebuild()
        var mixed = Invert.loadSession(beside: ws.cache)!
        mixed.lcc = [ws.captures.appendingPathComponent("missing.tif").path]
        try RollPersistence.write(mixed, to: ws.session)
        precondition(CacheManifest.status(captures: ws.captures, cache: ws.cache) == .stale)
        try rebuild()
        var duplicate = CacheManifest.read(cache: ws.cache)!
        duplicate.completed.append("img")
        try duplicate.write(cache: ws.cache)
        precondition(CacheManifest.status(captures: ws.captures, cache: ws.cache) == .incomplete)
        try rebuild()
    }

    private func exportPreflight() throws {
        let fm = FileManager.default
        let ws = Workspace(anyOf: root.appendingPathComponent("export-captures"))
        try fm.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        for i in 1...3 { try write(ws.captures.appendingPathComponent("one\(i).tif"), 256, 160, seed: i) }
        let prepared = try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true,
                                       out: ws.cache, cacheMasters: false, preparePreviews: true)
        let session = Invert.loadSession(beside: ws.cache)!
        let inputs = try FrameSource.originals(in: ws.captures, session: session, prepared: prepared)
        let frames = inputs.map { FrameItem(source: $0) }
        frames[0].edit.quarterTurns = 1
        frames[0].frameRect = .init(left: 4, top: 6, right: 12, bottom: 10)
        let draft = ExportDraft(metadata: .init(), parent: ws.captures, originalNames: frames.map { $0.name },
                                wantTIFF: true, wantJPEG: true, cropExport: true,
                                frameNumbers: nil, captureFolder: ws.captures)
        precondition(draft.summary.contains("6 files"))
        draft.wantTIFF = false
        precondition(draft.summary.contains("3 files"))
        draft.wantTIFF = true
        draft.filenamePattern = "{frame:03}"
        draft.folderChoice = .chosen
        precondition(draft.check.problem?.contains("capture folder") == true)
        draft.folderChoice = .custom
        draft.customFolder = "Prints"
        precondition(draft.check.problem == nil)
        let batch = RollExport(request: draft.request, frames: frames, workspace: ws)
        frames[0].edit.quarterTurns = 0
        let token = RollCancellation()
        var result: Result<Void, Error>?
        Task {
            do {
                try await batch.run(cancellation: token) { if $0 == 1 { token.cancel() } }
                result = .success(())
            } catch { result = .failure(error) }
        }
        waitFor { result != nil }
        guard case .failure(let error) = result, error is CancellationError else {
            preconditionFailure("Export did not stop at the first complete frame")
        }
        let folder = draft.request.destination
        let names = try fm.contentsOfDirectory(atPath: folder.path).sorted()
        precondition(names == ["001.jpg", "001.tif"])
        for name in names {
            let size = Invert.imageSize(folder.appendingPathComponent(name))
            precondition(size?.w == 144 && size?.h == 240, "Export must use the frozen edit and crop")
        }
        precondition(draft.check.problem?.contains("already exists") == true)
        draft.customFolder = "Second run"
        let changed = RollExport(request: draft.request, frames: frames, workspace: ws)
        try write(inputs[2].url, 250, 160, seed: 4)
        result = nil
        Task {
            do {
                try await changed.run(cancellation: RollCancellation()) { _ in }
                result = .success(())
            } catch { result = .failure(error) }
        }
        waitFor { result != nil }
        guard case .failure = result else { preconditionFailure("Changed negative was exported") }
        precondition(!fm.fileExists(atPath: draft.request.destination.path))

        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache,
                       cacheMasters: true)
        try CacheManifest.validateExport(captures: ws.captures, cache: ws.cache)
        for (i, source) in inputs.enumerated() {
            try fm.moveItem(at: source.url, to: root.appendingPathComponent("moved-\(i).tif"))
            if i == 0 {
                do {
                    try CacheManifest.validateExport(captures: ws.captures, cache: ws.cache)
                    preconditionFailure("A partially changed roll must not export stale masters")
                } catch { precondition(error.localizedDescription.contains("changed")) }
            }
        }
        try CacheManifest.validateExport(captures: ws.captures, cache: ws.cache)
        let store = RollStore()
        store.accept(ws.captures)
        precondition(store.canExport && store.frames.count == 3)
        precondition(!store.canReinvertRoll && !store.canReinvertFrame)
        store.reinvert(selectedOnly: false)
        precondition(!store.isProcessing && store.status.contains("original captures"))
        precondition(store.closeRoll())
    }

    private func preserveEdits() throws {
        let fm = FileManager.default
        let ws = Workspace(anyOf: root.appendingPathComponent("edits"))
        try fm.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        for i in 1...3 { try write(ws.captures.appendingPathComponent("pic\(i).tif"), 240, 144, seed: i) }
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache)
        let store = RollStore()
        precondition(store.open(ws))
        store.rotate()
        waitFor { fm.fileExists(atPath: ws.edits.path) }
        let old = try Data(contentsOf: ws.edits)
        store.bump(yellow: 2)
        store.hold()
        precondition(store.frames[1].edit.quarterTurns == 0 && store.frames[1].edit.yellow == 2)
        store.undo()
        precondition(store.frames[1].edit.isNeutral)
        store.redo()
        precondition(store.frames[1].edit.yellow == 2 && store.frames[1].edit.quarterTurns == 0)
        store.undo()
        store.undo()
        precondition(store.flushEdits())
        let restored = try Data(contentsOf: ws.edits)
        precondition(restored == old)
        let backup = ws.edits.appendingPathExtension("backup")
        let previous = try Data(contentsOf: backup)
        precondition(store.closeRoll() && store.open(ws) && store.closeRoll())
        let after = try Data(contentsOf: backup)
        precondition(previous == after && previous != old)
        let broken = Data("damaged".utf8)
        try broken.write(to: ws.edits)
        precondition(store.open(ws) && store.displayedStatus.contains("preserved"))
        precondition(store.closeRoll(), "Unchanged rolls should close without rewriting the file")
        let preserved = try Data(contentsOf: ws.edits)
        precondition(broken == preserved)
    }

    private func queuedEdits() throws {
        let first = Workspace(anyOf: root.appendingPathComponent("fast-edits"))
        let second = Workspace(anyOf: root.appendingPathComponent("retry-edits"))
        var absent = Edit()
        absent.yellow = 3
        try RollPersistence.write(["absent": absent], to: first.edits)
        let store = RollStore()
        func open(_ ws: Workspace) {
            store.workspace = ws
            store.frames = [FrameItem(url: ws.cache.appendingPathComponent("active.ntg.tif"))]
        }
        func read(_ url: URL) -> [String: Edit]? {
            try? JSONDecoder().decode([String: Edit].self, from: Data(contentsOf: url))
        }

        open(first)
        // No trip around the main run loop between presses. The first job
        // is already scheduled and should be followed by the latest state.
        for _ in 0..<12 { store.bump(density: 1) }
        store.rotate()
        store.undo()
        let latest = store.frames[0].edit
        precondition(latest.density == 12 && latest.quarterTurns == 0)
        waitFor { read(first.edits) == ["active": latest, "absent": absent] }
        let backup = read(first.edits.appendingPathExtension("backup"))
        precondition(backup?["active"]?.density == 1, "Intermediate edits should be coalesced")
        precondition(backup?["absent"] == absent)

        // A roll switch has to flush the last input before a pending main
        // queue completion can run. Old completions cannot clear new errors.
        store.redo()
        store.bump(density: -3)
        let last = store.frames[0].edit
        precondition(store.closeRoll())
        precondition(last.density == 9 && last.quarterTurns == 1 && read(first.edits)?["active"] == last)
        try FileManager.default.createDirectory(at: second.root, withIntermediateDirectories: true)
        let corrupt = Data("broken edits".utf8)
        try corrupt.write(to: second.edits)
        open(second)
        store.bump(cyan: 2)
        store.bump(yellow: 3)
        waitFor { store.displayedStatus.contains("existing file preserved") }
        store.status = "Ready"
        precondition(store.displayedStatus.contains("existing file preserved") && !store.closeRoll())
        let unchanged = try Data(contentsOf: second.edits)
        precondition(unchanged == corrupt && store.frames.count == 1)

        // The same synchronous flush is used before quitting and re-inverting.
        try RollPersistence.write([String: Edit](), to: second.edits, backup: false)
        precondition(store.flushEdits() && store.displayedStatus == "Ready")
        precondition(read(second.edits)?["active"] == store.frames[0].edit)
        precondition(read(first.edits)?["active"] == last && store.closeRoll())
    }
}
