import Foundation
import ImageIO

/// Optional black-box check of the packaged application. Every invocation
/// starts a new process and reads the preceding invocation's on-disk state.
struct CommandLineTests {
    let binary: URL

    @discardableResult
    private func invoke(_ arguments: [String], expecting failure: String? = nil) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = binary
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let log = String(decoding: data, as: UTF8.self)
        if let failure {
            precondition(process.terminationStatus == 1 && log.contains(failure), "\(arguments)\n\(log)")
        } else {
            precondition(process.terminationStatus == 0, "\(arguments)\n\(log)")
        }
        return log
    }

    /// Exercise real file parsing and dispatch in a fresh process, including
    /// a profile with its own inversion and a positive print-emulation profile.
    private func checkPrintModels(_ roll: Workspace, in root: URL, selection: [String]) throws {
        let cube = root.appendingPathComponent("identity.cube")
        let positive = root.appendingPathComponent("positive.icc")
        let negative = root.appendingPathComponent("negative.icc")
        var rows = ["LUT_3D_SIZE 2"]
        for i in 0..<8 { rows.append("\(i & 1) \((i >> 1) & 1) \(i >> 2)") }
        try Data(rows.joined(separator: "\n").utf8).write(to: cube)
        try PrintModelTests.iccFixture().write(to: positive)
        try PrintModelTests.iccFixture(inverting: true).write(to: negative)

        let shots = roll.captures.path
        let command = ["--render", shots]
        let proof = root.appendingPathComponent("profile.png")
        let common = selection + ["--max-edge", "320"]
        let target = command + [proof.path] + common
        try invoke(target + ["--output-icc", negative.path], expecting: "inverts negatives")
        try invoke(target + ["--print-lut", cube.path, "--output-icc", positive.path], expecting: "either")
        try invoke(target + ["--print-lut", cube.path, "--print-contrast", "calmer"], expecting: "built-in")
        try invoke(target + ["--output-icc", positive.path, "--highlight-rolloff", "softer"])
        let cubeProof = root.appendingPathComponent("cube.png")
        try invoke(command + [cubeProof.path] + common + ["--print-lut", cube.path, "--highlight-rolloff", "harder"])
        let profileSamples = try Master.load(proof)
        let lutSamples = try Master.load(cubeProof)
        precondition(profileSamples.width == 166 && profileSamples.height == 246)
        precondition(lutSamples.width == 166 && lutSamples.height == 246)
        precondition(lutSamples.planes != profileSamples.planes)
        let direct = root.appendingPathComponent("direct.png")
        try invoke(["--icc-only", negative.path, shots, direct.path, "--only", "scan B",
                    "--icc-scale", "perChannel", "--max-edge", "320"])
        let rawSize = Invert.imageSize(direct)
        precondition(rawSize?.w == 256 && rawSize?.h == 169)
        let source = CGImageSourceCreateWithURL(direct as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        precondition(image.bitsPerComponent == 8 && image.colorSpace?.name == CGColorSpace.sRGB)
        try invoke(["--icc-only", negative.path, shots, direct.path], expecting: "already exists")
    }

    private func checkBorderReport(_ roll: Workspace, in root: URL) throws {
        let fm = FileManager.default
        let before = try Data(contentsOf: roll.session)
        let destination = root.appendingPathComponent("reports")
        let summary = try invoke(["--debug-borders", roll.captures.path, "--out", destination.path])
        precondition(summary.contains("2 frame(s), 1 capture size group(s)"))
        let folders = try fm.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
        precondition(folders.count == 1)
        let files = try fm.contentsOfDirectory(at: folders[0], includingPropertiesForKeys: nil)
        precondition(files.count == 3 && files.allSatisfy { $0.pathExtension == "png" && Invert.imageSize($0) != nil })
        let after = try Data(contentsOf: roll.session)
        precondition(before == after && !fm.fileExists(atPath: roll.cache.path))
    }

    func run() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HORIZON_TEST_TMP"]!)
            .appendingPathComponent("CLI tests")
        let roll = Workspace(anyOf: root.appendingPathComponent("Rollo nº 2"))
        try fm.createDirectory(at: roll.captures, withIntermediateDirectories: true)
        let folder = roll.captures.path
        let w = 770, h = 508
        for name in ["scan A", "scan B"] {
            let rgb = (0..<(w * h * 3)).map { UInt16(($0 * 1177) % 30000 + 2000) }
            try Invert.writeMaster(rgb, w: w, h: h, to: roll.captures.appendingPathComponent("\(name).tif"))
        }
        let png = root.appendingPathComponent("small.png")
        let tiff = root.appendingPathComponent("originals.tif")
        let jpg = root.appendingPathComponent("cached.jpg")
        let disk = root.appendingPathComponent("cached.tif")
        let select = ["--only", "scan B", "--crop"]
        let help = try invoke(["--help"])
        precondition(help.contains("--no-cache"))
        try invoke(["--invert", folder, "--no-cache", "--cache-masters"], expecting: "either")
        try invoke(["--invert", folder, "--out", folder], expecting: "capture folder")
        try invoke(["--invert", folder, "--crop"], expecting: "does not apply")
        try invoke(["--invert", folder, "--no-cache"])
        let contents = try fm.contentsOfDirectory(atPath: roll.root.path)
        precondition(contents == ["session.json"])
        var session = Invert.loadSession(beside: roll.cache)!
        precondition(!session.cacheMasters)
        // Use a known asymmetric rectangle and saved quarter-turn so the
        // expected orientation is independent of this fixture's border texture.
        session.frameBorders["scan B"] = .init(left: 11, top: 3, right: 19, bottom: 5)
        try RollPersistence.write(session, to: roll.session)
        var edit = Edit()
        edit.density = 2
        edit.quarterTurns = 1
        try RollPersistence.write(["scan B": edit], to: roll.edits)
        try RollPersistence.saveMetadata(RollMetadata(title: "Valencia", filmCamera: "Film body",
            photographDate: "2026-09-28"), to: roll.metadata)
        try invoke(["--render", folder, tiff.path], expecting: "--only")
        try invoke(["--render", folder, roll.captures.appendingPathComponent("print.tif").path] + select,
                   expecting: "capture folder")
        let result = try invoke(["--render", folder, tiff.path] + select)
        precondition(result.contains("500x740"), result)
        try invoke(["--render", folder, tiff.path] + select, expecting: "already exists")
        try invoke(["--render", folder, png.path, "--max-edge", "320"] + select)
        let calmer = root.appendingPathComponent("calmer.png")
        try invoke(["--render", folder, calmer.path, "--max-edge", "320", "--print-contrast", "calmer"] + select)
        let normalSamples = try Master.load(png).planes
        let calmerSamples = try Master.load(calmer).planes
        precondition(normalSamples != calmerSamples)
        try invoke(["--render", folder, disk.path, "--highlight-rolloff", "softer"] + select,
                   expecting: "requires a LUT")
        let size = Invert.imageSize(png)!
        precondition(size.w == 166 && size.h == 246)
        precondition(!fm.fileExists(atPath: roll.cache.path))
        try checkPrintModels(roll, in: root, selection: select)
        try checkBorderReport(roll, in: root)
        try invoke(["--invert", folder, "--cache-masters"])
        let cached = Invert.loadSession(beside: roll.cache)!
        precondition(cached.cacheMasters && fm.fileExists(atPath: roll.cache.path))
        var diskSession = cached
        diskSession.frameBorders = session.frameBorders
        try RollPersistence.write(diskSession, to: roll.session)
        try invoke(["--render", folder, disk.path] + select)
        // ImageIO may serialize the IPTC fields in a different order in
        // two processes. Compare the decoded RGB16 and the tags separately.
        let originalImage = try Master.load(tiff)
        let cachedImage = try Master.load(disk)
        precondition(originalImage.planes == cachedImage.planes, "TIFF samples differ between storage modes")
        try invoke(["--render", folder, jpg.path] + select)
        for (url, depth) in [(tiff, 16), (disk, 16), (jpg, 8)] {
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
            precondition(props[kCGImagePropertyPixelWidth] as? Int == 500)
            precondition(props[kCGImagePropertyPixelHeight] as? Int == 740)
            precondition(props[kCGImagePropertyDepth] as? Int == depth)
            let iptc = props[kCGImagePropertyIPTCDictionary] as? NSDictionary
            precondition(iptc?[kCGImagePropertyIPTCObjectName] as? String == "Valencia")
            precondition(iptc?[kCGImagePropertyIPTCDateCreated] as? String == "20260928")
            precondition(iptc?[kCGImagePropertyIPTCCaptionAbstract] as? String
                == "Camera: Film body | Photograph date: 2026-09-28")
            let colourSpace = CGImageSourceCreateImageAtIndex(source, 0, nil)?.colorSpace
            precondition(colourSpace?.name == CGColorSpace.sRGB)
        }
        let existing = roll.captures.appendingPathComponent("scan A.tif")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: existing.path)
        let stale = root.appendingPathComponent("stale.jpg")
        try invoke(["--render", folder, stale.path] + select, expecting: "changed")
        let master = roll.cache.appendingPathComponent("scan B.ntg.tif")
        try invoke(["--render", master.path, stale.path], expecting: "changed")
        precondition(!fm.fileExists(atPath: stale.path))
        diskSession.lcc = [root.appendingPathComponent("missing-flat.tif").path]
        try RollPersistence.write(diskSession, to: roll.session)
        try invoke(["--invert", folder, "--auto-lcc"])
        precondition(Invert.loadSession(beside: roll.cache)?.lcc.isEmpty == true)
        try invoke(["--invert", folder, "--mono", "--colour"], expecting: "either")
        try invoke(["--invert", folder, "--border", "--no-border"], expecting: "either")
        try invoke(["--invert", folder, "--layout", "mono1", "--colour"], expecting: "grayscale")
        try invoke(["--invert", folder, "--mono", "--no-border"])
        try invoke(["--invert", folder])
        let off = Invert.loadSession(beside: roll.cache)!
        precondition(off.monochrome && !off.useBorder)
        try invoke(["--invert", folder, "--colour", "--border"])
        let on = Invert.loadSession(beside: roll.cache)!
        precondition(!on.monochrome && on.useBorder && on.cacheMasters)
        print("Packaged CLI, metadata, storage parity and export guards passed")
    }
}
