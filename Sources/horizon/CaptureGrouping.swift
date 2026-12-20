import Foundation
import ImageIO

extension Invert {
    struct CaptureGroups {
        let frames: [[URL]]
        let byOrder: Bool
    }

    private static let channelSuffix = try! NSRegularExpression(
        pattern: "[._-](r|g|b|1r?|2g?|3b?)$", options: .caseInsensitive)

    private static func channel(in stem: String) -> (name: String, index: Int)? {
        guard let match = channelSuffix.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
              let token = Range(match.range(at: 1), in: stem),
              let suffix = Range(match.range, in: stem) else { return nil }
        let index: Int
        switch stem[token].lowercased().first {
        case "1", "r": index = 0
        case "2", "g": index = 1
        default: index = 2
        }
        return (String(stem[..<suffix.lowerBound]), index)
    }

    static func captureStem(_ group: [URL]) -> String {
        guard let first = group.first else { return "" }
        let stem = first.deletingPathExtension().lastPathComponent
        return group.count == 3 ? channel(in: stem)?.name ?? stem : stem
    }

    /// Only use consecutive alphanumeric triples when the operator selected
    /// three captures and no filenames have channel labels.
    static func group(_ urls: [URL], layout: Layout) throws -> CaptureGroups {
        let files = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { throw Err("No supported captures found") }
        if layout == .rgb1 || layout == .mono1 {
            return CaptureGroups(frames: files.map { [$0] }, byOrder: false)
        }

        var keyed: [String: [Int: URL]] = [:]
        var unlabelled = 0
        for file in files {
            guard let (name, index) = channel(in: file.deletingPathExtension().lastPathComponent) else {
                unlabelled += 1
                continue
            }
            guard keyed[name]?[index] == nil else {
                throw Err("Duplicate \(["R", "G", "B"][index]) capture for \(name)")
            }
            keyed[name, default: [:]][index] = file
        }

        if keyed.isEmpty {
            guard files.count.isMultiple(of: 3) else {
                throw Err("Three captures per frame requires a multiple of three files")
            }
            let frames = stride(from: 0, to: files.count, by: 3).map { Array(files[$0..<($0 + 3)]) }
            return CaptureGroups(frames: frames, byOrder: true)
        }
        guard unlabelled == 0 else { throw Err("Mixed channel-labelled and unlabelled captures") }
        let incomplete = keyed.filter { $0.value.count != 3 }.keys.sorted()
        guard incomplete.isEmpty else {
            let examples = incomplete.prefix(3).joined(separator: ", ")
            throw Err("Incomplete RGB set for \(incomplete.count) frame(s) including \(examples)")
        }
        let frames = keyed.keys.sorted().map { name in
            (0..<3).compactMap { keyed[name]?[$0] }
        }
        return CaptureGroups(frames: frames, byOrder: false)
    }

    /// A stem is used as the key for edits, metadata and cached files.
    /// Use the same validation in the sheet and the background importer.
    static func plannedCaptures(_ urls: [URL], layout: Layout) throws -> CaptureGroups {
        let groups = try group(urls, layout: layout)
        var keys: Set<String> = []
        for frame in groups.frames {
            let name = captureStem(frame)
            let key = name.precomposedStringWithCanonicalMapping.folding(
                options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            guard !key.isEmpty, keys.insert(key).inserted else {
                throw Err("Capture names produce duplicate frames. Rename the captures.")
            }
        }
        return groups
    }

    /// A three-shot rig may also use an unlabelled white-light reference.
    /// Never average a broken set of labelled R/G/B files as white frames.
    static func flatGroups(_ files: [URL], layout: Layout) throws -> [[URL]] {
        if files.count == 1 { return [files] }
        let labelled = files.contains { channel(in: $0.deletingPathExtension().lastPathComponent) != nil }
        if layout.threeShot && !labelled && !files.count.isMultiple(of: 3) {
            return files.map { [$0] }
        }
        do {
            return try group(files, layout: layout).frames
        } catch {
            throw Err("Flat field. \(error.localizedDescription)")
        }
    }

    static func hasCompleteChannelGroups(_ urls: [URL]) -> Bool {
        guard urls.count.isMultiple(of: 3), let groups = try? group(urls, layout: .rgb3) else {
            return false
        }
        return !groups.byOrder
    }

    /// Suggest three captures only for complete labelled groups.
    static func suggestLayout(_ urls: [URL]) -> (layout: Layout, monochrome: Bool)? {
        guard let mono = monoCaptures(urls) else { return nil }
        let r = layoutAndFilm(threeShot: hasCompleteChannelGroups(urls), mono: mono)
        return (r.layout, r.monochrome)
    }

    static func monoCaptures(_ urls: [URL]) -> Bool? {
        guard let first = urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first else {
            return nil
        }
        if CaptureDecoder.isRAW(first) { return false }
        guard
              let src = CGImageSourceCreateWithURL(first as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return img.bitsPerPixel / max(img.bitsPerComponent, 1) < 3
    }

    static func layoutAndFilm(threeShot: Bool, mono: Bool)
        -> (layout: Layout, monochrome: Bool, settled: Bool) {
        if threeShot { return (mono ? .mono3 : .rgb3, false, false) }
        return mono ? (.mono1, true, true) : (.rgb1, false, false)
    }

}
