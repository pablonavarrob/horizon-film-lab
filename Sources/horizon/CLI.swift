import Foundation
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("horizon: \(message)\n".utf8))
    exit(1)
}

enum LaunchMode {
    case editor(URL?)
    case handled
}

/// Keep editor startup independent of the headless image commands.
func runCLI() -> LaunchMode {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.contains("--help") || args.contains("-h") {
        print("""
        Horizon [FOLDER]                        open the editor
        Horizon --invert FOLDER [--layout mono3|rgb3|rgb1|mono1] [--out CACHE]
                [--no-cache | --cache-masters] [--lcc DIR | --auto-lcc] [--only STEM]
                [--roll-base | --per-frame-base] [--border | --no-border] [--debug-border]
                [--mono | --colour]
                [--carrier-mask | --no-carrier-mask]
        Horizon --render MASTER.tif OUT.{tif,jpg,png}
        Horizon --render FOLDER OUT.{tif,jpg,png} --only STEM [--cache CACHE]
                [--dens N] [--cmy C M Y] [--gradation N] [--tone NAME]
                [--high soft|hard] [--shadow soft|hard] [--mono] [--crop] [--max-edge N]
                [--output-icc PROFILE | --print-lut NAME] [--legacy-curve | --new-curve]
                [--print-contrast calmer|normal|punchier] [--highlight-rolloff softer|normal|harder]
        Horizon --debug-borders FOLDER [--cache CACHE] [--out DEBUGDIR]
        Horizon --icc-only PROFILE CAPTURES OUT.{png,jpg} [--only STEM] [--max-edge N]
                [--icc-scale none|global|perChannel]
        Horizon --time-redraw MASTER.tif
        Horizon --check-grade
        """)
        return .handled
    }
    guard args.contains(where: { $0.hasPrefix("--") }) else {
        return .editor(args.first.flatMap { $0.hasPrefix("-") ? nil : URL(fileURLWithPath: $0) })
    }
    do {
        let command = try FilmCommand(args)
        try command.run()
        return .handled
    } catch {
        fail(error.localizedDescription)
    }
}

private struct FilmCommand {
    private let verb: String
    private let arguments: [String]
    private let options: [String: [String]]

    init(_ args: [String]) throws {
        let verbs = ["--invert": 1, "--render": 2, "--debug-borders": 1,
                     "--icc-only": 3, "--time-redraw": 1, "--check-grade": 0]
        let counts = ["--layout": 1, "--lcc": 1, "--cache": 1, "--out": 1, "--only": 1,
                      "--max-edge": 1, "--dens": 1, "--cmy": 3, "--tone": 1, "--high": 1,
                      "--shadow": 1, "--gradation": 1, "--print-lut": 1, "--output-icc": 1,
                      "--icc-scale": 1, "--xhigh": 1, "--xshadow": 1, "--knee": 2,
                      "--print-contrast": 1, "--highlight-rolloff": 1]
        let switches: Set<String> = ["--carrier-mask", "--no-carrier-mask", "--roll-base", "--per-frame-base",
                                     "--border", "--no-border", "--debug-border", "--mono", "--colour",
                                     "--crop", "--new-curve",
                                     "--legacy-curve", "--no-cache", "--cache-masters", "--auto-lcc"]
        var parsed: [String: [String]] = [:]
        var index = 0
        while index < args.count {
            let key = args[index]
            guard let count = verbs[key] ?? counts[key] ?? (switches.contains(key) ? 0 : nil) else {
                throw Err("Unknown argument \(key). See --help.")
            }
            index += 1
            let values = Array(args[index...].prefix(count))
            guard values.count == count, !values.contains(where: { $0.hasPrefix("--") }) else {
                throw Err("\(key) needs \(count) argument(s)")
            }
            guard parsed[key] == nil else { throw Err("Repeated argument \(key)") }
            parsed[key] = values
            index += count
        }
        let commands = parsed.keys.filter { verbs[$0] != nil }
        guard commands.count == 1, let name = commands.first else { throw Err("Choose one command. See --help.") }
        for (a, b) in [("--carrier-mask", "--no-carrier-mask"), ("--roll-base", "--per-frame-base"),
                       ("--no-cache", "--cache-masters"), ("--legacy-curve", "--new-curve"),
                       ("--mono", "--colour"), ("--border", "--no-border"),
                       ("--lcc", "--auto-lcc"), ("--highlight-rolloff", "--knee"), ("--print-lut", "--output-icc")] where parsed[a] != nil && parsed[b] != nil {
            throw Err("Choose either \(a) or \(b)")
        }
        let printOptions: Set<String> = ["--print-lut", "--output-icc", "--legacy-curve", "--new-curve",
                                         "--mono", "--xhigh", "--xshadow", "--knee",
                                         "--print-contrast", "--highlight-rolloff"]
        let allowed: Set<String>
        switch name {
        case "--invert":
            allowed = ["--layout", "--out", "--only", "--lcc", "--auto-lcc", "--roll-base", "--per-frame-base",
                       "--border", "--no-border", "--debug-border", "--mono", "--colour",
                       "--no-cache", "--cache-masters",
                       "--carrier-mask", "--no-carrier-mask"]
        case "--debug-borders":
            allowed = ["--cache", "--out"]
        case "--icc-only":
            allowed = ["--only", "--max-edge", "--icc-scale"]
        case "--render":
            allowed = printOptions.union(["--cache", "--only", "--max-edge", "--crop", "--dens",
                                          "--cmy", "--gradation", "--tone", "--high", "--shadow"])
        case "--time-redraw":
            allowed = printOptions
        default:
            allowed = []
        }
        for key in parsed.keys.sorted() where key != name && !allowed.contains(key) {
            throw Err("\(key) does not apply to \(name). See --help.")
        }
        if parsed["--tone"] != nil && (parsed["--high"] != nil || parsed["--shadow"] != nil) {
            throw Err("Choose a --tone preset or individual --high and --shadow grades")
        }
        verb = name
        arguments = parsed[name] ?? []
        options = parsed
    }

    private func has(_ key: String) -> Bool { options[key] != nil }
    private func value(_ key: String) -> String? { options[key]?.first }
    private func url(_ key: String) -> URL? { value(key).map { URL(fileURLWithPath: $0) } }

    func run() throws {
        try configurePrint()
        if verb == "--check-grade" { checkGrade(); return }
        let input = URL(fileURLWithPath: arguments[0])
        var edge: Int?
        if let text = value("--max-edge") {
            guard let n = Int(text), n > 0 else { throw Err("--max-edge needs a positive integer") }
            edge = n
        }
        switch verb {
        case "--invert":
            try invert(input)
        case "--debug-borders":
            let cache = url("--cache") ?? defaultCache(input)
            guard let session = Invert.loadSession(beside: cache),
                  let layout = Invert.Layout(rawValue: session.layout) else { throw Err("No readable roll session") }
            let destination = url("--out") ?? cache.deletingLastPathComponent().appendingPathComponent("debug/borders")
            let report = try Invert.writeBorderDiagnostics(dir: input, layout: layout, out: cache, destination: destination)
            print(report.summary)
            print("Preview: \(report.preview.path)")
        case "--icc-only":
            let directory = URL(fileURLWithPath: arguments[1])
            let captures = RollStore.captures(in: directory)
            guard let layout = Invert.suggestLayout(captures)?.layout else { throw Err("No readable captures") }
            let groups = try Invert.plannedCaptures(captures, layout: layout).frames
            let selected = value("--only")
            guard let group = groups.first(where: { selected == nil || Invert.captureStem($0) == selected }) else {
                throw Err("Frame not found")
            }
            guard let scale = ICCOnly.Scale(rawValue: value("--icc-scale") ?? "global") else {
                throw Err("Unknown ICC scale")
            }
            let output = URL(fileURLWithPath: arguments[2])
            if output.pathExtension.lowercased() == "png" {
                try ExportRequest.checkPhotographFolder(output.deletingLastPathComponent(), captures: directory)
            }
            try ICCOnly.render(frame: group, layout: layout, profile: input, to: output,
                               maxEdge: edge, scale: scale)
        case "--time-redraw":
            try timeRedraw(input)
        case "--render":
            try render(input, to: URL(fileURLWithPath: arguments[1]), edge: edge)
        default:
            throw Err("Unknown command")
        }
    }

    private func defaultCache(_ folder: URL) -> URL {
        let ws = Workspace(anyOf: folder)
        // New runs share the editor's workspace. Continue older headless
        // rolls in place when they have no Horizon or Frontier session.
        let legacy = folder.appendingPathComponent(".cache")
        if !FileManager.default.fileExists(atPath: ws.session.path),
           Invert.loadSession(beside: legacy) != nil { return legacy }
        return ws.cache
    }

    private func invert(_ dir: URL) throws {
        let cache = url("--out") ?? defaultCache(dir)
        try ExportRequest.checkPhotographFolder(cache, captures: dir)
        let saved = Invert.loadSession(beside: cache)
        let suggestion = Invert.suggestLayout(RollStore.captures(in: dir))
        let layoutName = value("--layout") ?? saved?.pendingLayout ?? saved?.layout
            ?? suggestion?.layout.rawValue ?? "rgb1"
        guard let layout = Invert.Layout(rawValue: layoutName) else { throw Err("Unknown layout \(layoutName)") }
        if layout == .mono1 && has("--colour") {
            throw Err("A single grayscale capture needs --mono. Choose an RGB layout for colour.")
        }
        // Unspecified settings preserve the roll. Every saved switch has a
        // matching inverse so a later invocation can undo the choice.
        func choice(_ enable: String, _ disable: String) -> Bool? {
            if has(enable) { return true }
            if has(disable) { return false }
            return nil
        }
        let mono = layout == .mono1 || (choice("--mono", "--colour") ?? saved?.monochrome ?? false)
        let perFrame = choice("--per-frame-base", "--roll-base") ?? saved?.perFrameBase ?? true
        let border = choice("--border", "--no-border") ?? saved?.useBorder ?? true
        let carrier = choice("--carrier-mask", "--no-carrier-mask")
        let disk = choice("--cache-masters", "--no-cache")
        let references = saved?.pendingFlatFields ?? saved?.lcc ?? []
        var flats = has("--auto-lcc") ? [] : references.map { URL(fileURLWithPath: $0) }
        if let lcc = url("--lcc") {
            let files = try CaptureDecoder.files(in: lcc)
            guard !files.isEmpty else { throw Err("No flat-field captures in \(lcc.path)") }
            flats = files.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        try Invert.run(dir: dir, layout: layout, perFrameBase: perFrame, out: cache,
                       only: value("--only").map { Set([$0]) },
                       useBorder: border,
                       lcc: flats, debugBorder: has("--debug-border"), monochrome: mono,
                       carrierMaskEnabled: carrier, cacheMasters: disk, progress: { print($0) })
    }

    private func configurePrint() throws {
        if let name = value("--print-lut") {
            let direct = URL(fileURLWithPath: name)
            let path = FileManager.default.fileExists(atPath: name) ? direct
                : PrintLUT.bundled().first { $0.lastPathComponent.localizedCaseInsensitiveContains(name) } ?? direct
            let lut = try PrintLUT.load(path)
            Paper.printLUT = lut
            print("Print LUT: \(lut.name)  \(lut.size)^3")
        }
        if let path = url("--output-icc") {
            let profile = try ICCOnly.Transform.loadPrint(path)
            Paper.outputICC = profile
            print("Print ICC: \(profile.name)  \(profile.grid)^3")
        }
        if has("--mono") { Paper.monochrome = true }
        if has("--legacy-curve") { Paper.newCurve = false }
        if has("--new-curve") { Paper.newCurve = true }
        func number(_ text: String) throws -> Double {
            guard let result = Double(text), result.isFinite else { throw Err("Invalid number \(text)") }
            return result
        }
        let external = Paper.printLUT != nil || Paper.outputICC != nil
        if external && (has("--print-contrast") || has("--xhigh") || has("--xshadow")) {
            throw Err("Print contrast and crossover apply only to the built-in RA-4 model")
        }
        if (has("--highlight-rolloff") || has("--knee")) && (!external || !Paper.newCurve) {
            throw Err("Highlight rolloff requires a LUT or ICC and the shouldered curve")
        }
        if let v = value("--print-contrast")?.lowercased() {
            guard let preset = Paper.contrastChoices.first(where: { $0.label.lowercased() == v }) else {
                throw Err("Choose calmer, normal or punchier for --print-contrast")
            }
            Paper.directSpan = preset.value
        }
        if let v = value("--highlight-rolloff")?.lowercased() {
            guard let preset = Paper.rolloffChoices.first(where: { $0.label.lowercased() == v }) else {
                throw Err("Choose softer, normal or harder for --highlight-rolloff")
            }
            Paper.kneeHigh = preset.value
        }
        if let v = value("--xhigh") { Paper.crossoverHigh = try number(v) }
        if let v = value("--xshadow") { Paper.crossoverShadow = try number(v) }
        if let k = options["--knee"] {
            Paper.kneeHigh = try number(k[0])
            Paper.kneeLow = try number(k[1])
        }
    }

    private func adjustments(over saved: Edit) throws -> Edit {
        func grade(_ text: String) throws -> Paper.Grade {
            switch text.lowercased() {
            case "soft": return .soft
            case "soft2", "soft+": return .soft2
            case "hard": return .hard
            case "hard2", "hard+": return .hard2
            case "std", "standard": return .standard
            default: throw Err("Unknown grade \(text)")
            }
        }
        func integer(_ text: String) throws -> Int {
            guard let n = Int(text) else { throw Err("Invalid integer \(text)") }
            return n
        }
        var edit = saved
        if let d = value("--dens") { edit.density = try integer(d).clamped(Paper.densRange) }
        if let cmy = options["--cmy"] {
            let values = try cmy.map { try integer($0).clamped(Paper.cmyRange) }
            edit.cyan = values[0]
            edit.magenta = values[1]
            edit.yellow = values[2]
        }
        if let g = value("--gradation") {
            let (low, high) = Paper.gradationRange
            edit.gradation = min(max(try integer(g), low), high)
        }
        if let h = value("--high") { edit.high = try grade(h) }
        if let s = value("--shadow") { edit.shadow = try grade(s) }
        if let text = value("--tone")?.lowercased() {
            guard let button = Paper.ToneButton.allCases.first(where: {
                $0.rawValue.lowercased() == text || $0.label.lowercased().replacingOccurrences(of: " ", with: "-") == text
            }) else { throw Err("Unknown tone \(text)") }
            edit.apply(button)
        }
        return edit
    }

    private func render(_ input: URL, to output: URL, edge: Int?) throws {
        let type: UTType
        switch output.pathExtension.lowercased() {
        case "tif", "tiff": type = .tiff
        case "jpg", "jpeg": type = .jpeg
        case "png": type = .png
        default: throw Err("Use a TIFF, JPEG or PNG output extension")
        }
        let start = Date()
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: input.path, isDirectory: &directory) else {
            throw Err("Missing input \(input.path)")
        }
        let folder = directory.boolValue
        if !folder && (has("--only") || has("--cache")) {
            throw Err("--only and --cache require a roll folder")
        }
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw Err("\(output.lastPathComponent) already exists. Choose a different name or folder.")
        }
        let cache = url("--cache") ?? (folder ? defaultCache(input) : input.deletingLastPathComponent())
        let session = Invert.loadSession(beside: cache)
        guard session?.hasPendingChanges != true else { throw Err("Re-invert the whole roll before exporting") }
        let source: FrameSource
        var saved = Edit()
        var metadata: [String: Any] = [:]
        if folder {
            guard let session else { throw Err("Run --invert on the roll first") }
            try CacheManifest.validateExport(captures: input, cache: cache)
            if type != .jpeg {
                try ExportRequest.checkPhotographFolder(output.deletingLastPathComponent(), captures: input)
            }
            let frames = session.cacheMasters ? FrameSource.cached(in: cache)
                : try FrameSource.originals(in: input, session: session)
            let name = value("--only")
            guard let selected = frames.first(where: { name == $0.name || (name == nil && frames.count == 1) }) else {
                throw Err("Choose a frame with --only STEM")
            }
            source = selected
            let root = cache.deletingLastPathComponent()
            let edits = root.appendingPathComponent("edits.json")
            if FileManager.default.fileExists(atPath: edits.path) {
                saved = try JSONDecoder().decode([String: Edit].self, from: Data(contentsOf: edits))[source.name] ?? Edit()
            }
            metadata = try RollPersistence.loadMetadata(from: root.appendingPathComponent("metadata.json")).imageProperties
        } else {
            guard session?.sourceRecipe == nil else { throw Err("This roll uses originals. Render the roll folder instead.") }
            source = FrameSource(master: input)
            let root = cache.deletingLastPathComponent()
            let inWorkspace = cache.lastPathComponent == "cache" &&
                ["Horizon", "Frontier"].contains(root.lastPathComponent)
            if inWorkspace || cache.lastPathComponent == ".cache" {
                let captures = inWorkspace ? root.deletingLastPathComponent() : root
                try CacheManifest.validateExport(captures: captures, cache: cache)
                if let manifest = CacheManifest.read(cache: cache), !manifest.expected.contains(source.name) {
                    throw Err("This master belongs to an inactive capture layout")
                }
                if type != .jpeg {
                    try ExportRequest.checkPhotographFolder(output.deletingLastPathComponent(), captures: captures)
                }
            }
        }
        if session?.monochrome == true { Paper.monochrome = true }
        let geometry = RollGeometry(session)
        let edit = try adjustments(over: saved)
        let master = try source.load(maxEdge: edge, frame: geometry.statisticsGate(for: source.name),
                                     crop: has("--crop") ? geometry.frames[source.name] : nil)
        let loaded = Date()
        let result = master.render(edit, .current)
        try result.write(to: output, as: type, metadata: metadata)
        print(String(format: "%dx%d  levels %.3f–%.3f  load %.2fs  render+write %.2fs",
                     result.width, result.height, master.ends.lo, master.ends.hi,
                     loaded.timeIntervalSince(start), Date().timeIntervalSince(loaded)))
    }

    private func timeRedraw(_ input: URL) throws {
        let master = try Master.load(input, maxEdge: Master.previewEdge)
        var graded = Edit()
        graded.density = 6
        graded.high = .hard2
        graded.shadow = .soft2
        func time(_ operation: () throws -> Void) rethrows -> Double {
            let start = DispatchTime.now()
            for _ in 0..<5 { try operation() }
            return Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 5e6
        }
        for (label, edit) in [("neutral", Edit()), ("hard/soft", graded)] {
            let image = try master.cgImage(edit, bits: 8)
            let render = try time { _ = try master.cgImage(edit, bits: 8) }
            let histogram = time { _ = Scopes.of(image, mask: nil, anchor: 0.5) }
            let parade = time { _ = Parade.of(image, mask: nil) }
            print(String(format: "%@ · redraw %.2f ms · histogram %.2f ms · parade %.2f ms",
                         label, render, histogram, parade))
        }
    }
}
