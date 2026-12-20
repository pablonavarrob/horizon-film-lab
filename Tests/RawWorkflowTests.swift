import Foundation
import ImageIO

/// Opt-in because Core Image needs a working renderer. The fixture is a
/// single-strip, uncompressed DNG with a Bayer mosaic and a darker upper half.
struct RawWorkflowTests {
    let w = 1500, h = 1000

    private func writeDNG(_ url: URL) throws {
        func word<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        var tags: [(id: UInt16, type: UInt16, count: UInt32, bytes: Data)] = []
        func shorts(_ tag: UInt16, _ values: UInt16...) {
            tags.append((tag, 3, UInt32(values.count), values.reduce(into: Data()) { $0 += word($1) }))
        }
        func long(_ tag: UInt16, _ n: Int) { tags.append((tag, 4, 1, word(UInt32(n)))) }
        func bytes(_ tag: UInt16, _ values: [UInt8]) {
            tags.append((tag, 1, UInt32(values.count), Data(values)))
        }
        func text(_ tag: UInt16, _ string: String) {
            let data = Data((string + "\0").utf8)
            tags.append((tag, 2, UInt32(data.count), data))
        }
        func rationals(_ tag: UInt16, _ values: [Int32], signed: Bool = false) {
            let payload = values.reduce(into: Data()) { $0 += word($1) + word(Int32(100)) }
            tags.append((tag, signed ? 10 : 5, UInt32(values.count), payload))
        }

        long(254, 0)
        long(256, w)
        long(257, h)
        shorts(258, 16)
        shorts(259, 1)
        shorts(262, 32803) // PhotometricInterpretation = CFA
        text(271, "Horizon")
        text(272, "Test negative")
        long(273, 0) // Placeholder for StripOffsets
        shorts(274, 1)
        shorts(277, 1)
        long(278, h)
        long(279, w * h * 2)
        shorts(284, 1)
        shorts(33421, 2, 2)
        bytes(33422, [0, 1, 1, 2]) // RGGB
        bytes(50706, [1, 4, 0, 0])
        bytes(50707, [1, 1, 0, 0])
        text(50708, "Horizon Test negative")
        bytes(50710, [0, 1, 2])
        shorts(50711, 1)
        shorts(50713, 1, 1)
        shorts(50714, 64)
        long(50717, 65535)
        rationals(50718, [100, 100])
        shorts(50719, 0, 0)
        shorts(50720, UInt16(w), UInt16(h))
        rationals(50721, [68, -13, -6, -32, 116, 18, -7, 14, 66], signed: true)
        rationals(50728, [60, 100, 80])
        rationals(50730, [0], signed: true)
        shorts(50778, 21)

        var data = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0]) + word(UInt16(tags.count))
        let offset = data.count + 12 * tags.count + 4
        var extras = Data()
        var strip = 0
        for tag in tags {
            data += word(tag.id) + word(tag.type) + word(tag.count)
            if tag.id == 273 { strip = data.count }
            if tag.bytes.count <= 4 {
                data += tag.bytes + Data(count: 4 - tag.bytes.count)
            } else {
                data += word(UInt32(offset + extras.count))
                extras += tag.bytes
                if !extras.count.isMultiple(of: 2) { extras.append(0) }
            }
        }
        data += Data(count: 4) + extras
        data.replaceSubrange(strip..<(strip + 4), with: word(UInt32(data.count)))
        let sensor = (0..<(w * h)).map { index -> UInt16 in
            let x = index % w, y = index / w
            let scale = [0.60, 1.0, 1.0, 0.8][(y % 2) * 2 + x % 2]
            let light = 5000 + y * 18 + x * 5
            return UInt16(Double(light) * scale + 64).littleEndian
        }
        sensor.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url)
    }

    func run() throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HORIZON_TEST_TMP"]!)
        let ws = Workspace(anyOf: root.appendingPathComponent("dng-roll"))
        let fm = FileManager.default
        try fm.createDirectory(at: ws.captures, withIntermediateDirectories: true)
        let dng = ws.captures.appendingPathComponent("mosaic.dng")
        try writeDNG(dng)
        let image = try CaptureDecoder.planes(dng)
        precondition(image.w == w && image.h == h)
        for plane in image.p {
            let top = plane[100 * w + w / 2], bottom = plane[(h - 100) * w + w / 2]
            precondition(top.isFinite && top > 0 && bottom > top * 1.5,
                         "Unexpected DNG orientation or missing RAW signal")
        }
        let green = try CaptureDecoder.planes(dng, channel: 1)
        precondition(green.p.count == 1 && green.p[0] == image.p[1])
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache,
                       cacheMasters: false)
        precondition(!fm.fileExists(atPath: ws.cache.path))
        let session = Invert.loadSession(beside: ws.cache)!
        let source = try FrameSource.originals(in: ws.captures, session: session)[0]
        let gate = RollGeometry(session).statisticsGate(for: source.name)
        let direct = try source.load(frame: gate)
        precondition(direct.ends.lo > 0 && direct.ends.hi > direct.ends.lo)
        let term = Master.Terminator(icc: nil, lut: nil, mono: false)
        try source.export(Edit(), frame: nil, gate: gate, to: root, tiff: true, jpeg: true, term: term)
        for ext in ["jpg", "tif"] {
            let output = root.appendingPathComponent("mosaic." + ext)
            let size = Invert.imageSize(output)
            precondition(size?.w == w && size?.h == h)
        }
        try Invert.run(dir: ws.captures, layout: .rgb1, perFrameBase: true, out: ws.cache,
                       cacheMasters: true)
        let cached = try Master.load(ws.cache.appendingPathComponent("mosaic.ntg.tif"), frame: gate)
        precondition(cached.planes == direct.planes && cached.ends == direct.ends)
        print("Synthetic DNG decode, orientation, export and cache comparison passed")
    }
}
