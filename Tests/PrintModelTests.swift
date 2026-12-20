import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PrintModelTests {
    let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HORIZON_TEST_TMP"]!)
        .appendingPathComponent("print-models", isDirectory: true)

    func run() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lut = try testCube()
        let icc = try testICC()
        testRenderer(lut: lut, icc: icc)
        try testBitmaps()
        try testNarrowProofs(icc)
        try testBitmapReconstruction()
        try testMappedMaster()
        testStatistics()
        print("RA-4, ICC, 3D LUT, bitmap and order-statistic tests passed")
    }

    private func testCube() throws -> PrintLUT {
        let path = directory.appendingPathComponent("example.cube")
        var rows = ["\u{feff}TITLE \"test\"", "LUT_3D_SIZE\t2", "DOMAIN_MIN -1 0 0", "DOMAIN_MAX 1 1 2"]
        for b in 0...1 { for g in 0...1 { for r in 0...1 {
            rows.append("\(r)\t\(g)  \(b) # cell")
        } } }
        try Data(rows.joined(separator: "\r\n").utf8).write(to: path)
        let lut = try PrintLUT.load(path)
        let sample = lut.sample(0, 0.75, 0.5)
        precondition(sample.0 == 0.5 && sample.1 == 0.75 && sample.2 == 0.25)
        let clipped = lut.sample(-2, 2, 99)
        precondition(clipped.0 == 0 && clipped.1 == 1 && clipped.2 == 1)
        for bad in ["LUT_3D_SIZE \(Int.max)", "LUT_1D_SIZE 2", "LUT_3D_SIZE 2\nNaN 0 1",
                    "DOMAIN_MAX -1 1 1", "DOMAIN_MIN 0 0 inf", "LUT_3D_INPUT_RANGE 0 1e-39"] {
            let text = rows.joined(separator: "\n") + "\n" + bad
            try Data(text.utf8).write(to: path)
            do {
                _ = try PrintLUT.load(path)
                preconditionFailure("Invalid LUT was accepted: \(bad)")
            } catch { }
        }
        return lut
    }

    /// Small RGB → XYZ A2B0 table with identity input/output curves.
    static func iccFixture(inverting: Bool = false) -> Data {
        let base = 144
        var bytes = Data(count: base + 52 + 12 + 48 + 12)
        func put(_ text: String, _ offset: Int) {
            bytes.replaceSubrange(offset..<(offset + 4), with: text.utf8)
        }
        func word(_ n: Int, _ offset: Int) {
            bytes[offset] = UInt8((n >> 8) & 255)
            bytes[offset + 1] = UInt8(n & 255)
        }
        word(bytes.count, 2)
        put("RGB ", 16)
        put("XYZ ", 20)
        put("acsp", 36)
        word(1, 130)
        put("A2B0", 132)
        word(base, 138)
        word(bytes.count - base, 142)
        put("mft2", base)
        bytes[base + 8] = 3
        bytes[base + 9] = 3
        bytes[base + 10] = 2
        for i in 0..<3 { word(1, base + 12 + 16 * i) }
        word(2, base + 48)
        word(2, base + 50)
        for c in 0...2 {
            word(65535, base + 54 + c * 4)
            word(65535, base + 114 + c * 4)
        }
        for i in 0..<8 {
            for c in 0...2 {
                let white = (i & (4 >> c)) != 0
                word(white != inverting ? 32768 : 0, base + 64 + i * 6 + c * 2)
            }
        }
        return bytes
    }

    private func testICC() throws -> ICCOnly.Transform {
        let path = directory.appendingPathComponent("mock.icc")
        var bytes = Self.iccFixture()
        try bytes.write(to: path)
        let profile = try ICCOnly.Transform.load(path)
        precondition(!profile.invertsTone)
        let result = profile.apply((0.25, 0.5, 0.75))
        precondition(abs(result.0 - 0.25) < 1e-5 && abs(result.1 - 0.5) < 1e-5 && abs(result.2 - 0.75) < 1e-5)
        func expectRejection() throws {
            try bytes.write(to: path)
            do {
                _ = try ICCOnly.Transform.load(path)
                preconditionFailure("Accepted an incompatible ICC table")
            } catch { }
        }
        bytes.replaceSubrange(20..<24, with: "Lab ".utf8)
        try expectRejection()
        bytes = Self.iccFixture()
        bytes[143] = 80  // Declared A2B0 length cuts the CLUT short.
        try expectRejection()
        bytes = Self.iccFixture()
        bytes.removeLast()
        try expectRejection()
        return profile
    }

    /// Scalar reference for the pre-optimization path. Visit all 65536
    /// possible input values in each channel, in three different orders.
    private func testRenderer(lut: PrintLUT, icc: ICCOnly.Transform) {
        let codes = (0..<65536).map { UInt16($0) }
        let planes = [codes, codes.map { $0 &* 31 }, codes.map { 65535 - $0 }]
        let master = Master(url: directory, width: 256, height: 256, planes: planes,
                            frameMask: nil, ends: (0.102, 0.847, 0.437))
        var edit = Edit()
        edit.cyan = 3
        edit.autoYellow = 1.4
        edit.magenta = -3
        edit.high = .hard2
        edit.shadow = .soft
        edit.gradation = 3
        edit.density = -2
        let models: [Master.Terminator] = [
            .init(icc: nil, lut: nil, mono: false),
            .init(icc: nil, lut: nil, mono: true, span: 1.2),
            .init(icc: nil, lut: nil, mono: false, newCurve: false, span: 1.6,
                  crossoverHigh: 0, crossoverShadow: 0),
            .init(icc: nil, lut: lut, mono: false),
            .init(icc: icc, lut: nil, mono: true),
            .init(icc: icc, lut: nil, mono: false, newCurve: false)
        ]
        for term in models {
            let optimized = master.render16(edit, term)
            let gamma = master.autoGamma(term, edit)
            let aim = Master.aimTarget(term, edit)
            let slopes = Master.toneSlopes(edit, newCurve: term.newCurve)
            let offsets = Master.cmyOffsets(edit)
            let balance = [offsets.0, offsets.1, offsets.2]
            func input(_ code: UInt16, _ channel: Int) -> Float {
                Float(Master.curveValue(Double(code) / 65535, lo: master.ends.lo, hi: master.ends.hi,
                    gamma: gamma, aim: aim, slopes: slopes, offset: balance[channel],
                    shoulder: term.newCurve && term.clampsHard, kneeHigh: term.kneeHigh, kneeLow: term.kneeLow))
            }
            func paper(_ value: Float, _ channel: Int) -> Float {
                Float(Paper.transfer(Master.directExposure(Double(value), span: term.span), channel: channel,
                                     crossoverHigh: term.crossoverHigh, crossoverShadow: term.crossoverShadow))
            }
            for i in codes.indices {
                let r = input(planes[0][i], 0), g = input(planes[1][i], 1), b = input(planes[2][i], 2)
                let o: (Float, Float, Float)
                if let profile = term.icc {
                    o = profile.srgb((r, g, b))
                } else if let model = term.lut {
                    let v = model.sample(r, g, b)
                    o = (PrintLUT.toSRGB(v.0), PrintLUT.toSRGB(v.1), PrintLUT.toSRGB(v.2))
                } else {
                    o = (paper(r, 0), paper(g, 1), paper(b, 2))
                }
                if term.mono {
                    let y = Paper.lumaW.0 * Paper.srgbDecode(Double(o.0))
                          + Paper.lumaW.1 * Paper.srgbDecode(Double(o.1))
                          + Paper.lumaW.2 * Paper.srgbDecode(Double(o.2))
                    let grey = Master.u16(Paper.srgbEncode(y))
                    precondition(optimized[3 * i] == grey && optimized[3 * i + 1] == grey && optimized[3 * i + 2] == grey)
                } else {
                    precondition(optimized[3 * i] == Master.u16(Double(o.0)))
                    precondition(optimized[3 * i + 1] == Master.u16(Double(o.1)))
                    precondition(optimized[3 * i + 2] == Master.u16(Double(o.2)))
                }
            }
        }
        for span in [1.2, 1.4, 1.6] {
            let aim = Master.aimValue(icc: nil, lut: nil, span: span)
            let v = Master.outLinear((aim, aim, aim), icc: nil, lut: nil, span: span)
            let y = Paper.lumaW.0 * v.0 + Paper.lumaW.1 * v.1 + Paper.lumaW.2 * v.2
            precondition(abs(y - Paper.printAim) < 1e-6)
            for c in 0...2 {
                var previous = -1.0
                for i in 0...4096 {
                    let result = Paper.transfer(Master.directExposure(Double(i) / 4096, span: span), channel: c)
                    precondition(result.isFinite && result >= previous && (0...1).contains(result))
                    previous = result
                }
            }
        }
    }

    /// Test every integer code and odd buffer lengths. The normal import
    /// computes densities before the base is known, while a reopened image
    /// may apply the saved base directly to each possible sample.
    private func testBitmapReconstruction() throws {
        let width = 289, height = 229
        let rgb = (0..<(width * height * 3)).map { UInt16(truncatingIfNeeded: $0 &* 907) }
        let source = RenderedImage(rgb: rgb, width: width, height: height)
        let base = [0.2444, 0.522277, 0.77983]
        for (ext, type, depth) in [("tif", UTType.tiff, 16), ("png", .png, 16), ("png", .png, 8)] {
            let url = directory.appendingPathComponent("codes-\(depth).\(ext)")
            try ImageExport.write(source.cgImage(bits: depth), to: url, as: type)
            let bitmap = try BitmapCapture(url)
            for layout in [Invert.Layout.rgb1, .mono1] {
                var (planes, w, h) = try Invert.frame([url], layout: layout)
                Invert.densityInPlace(&planes, dark: nil, response: nil)
                let normal = Invert.encode(&planes, w: w, h: h, base: base)
                let direct = bitmap.inverted(mono: layout == .mono1, base: base)
                precondition(normal.rgb == direct.rgb && direct.width == w && direct.height == h)
            }
        }
    }

    private func testNarrowProofs(_ profile: ICCOnly.Transform) throws {
        for (w, h) in [(5, 1032), (1032, 5)] {
            let rgb = [UInt16](repeating: 33001, count: w * h * 3)
            let url = directory.appendingPathComponent("narrow-\(w).tif")
            try Invert.writeMaster(rgb, w: w, h: h, to: url)
            for edge in [1, 8, 170] {
                let master = try Master.load(url, maxEdge: edge)
                precondition(max(master.width, master.height) <= edge)
                precondition(min(master.width, master.height) == 1)
                precondition(master.planes.allSatisfy { $0.allSatisfy { $0 == 33001 } })
                let proof = try ICCOnly.image(frame: [url], layout: .rgb1, transform: profile,
                                              maxEdge: edge, scale: .none)
                precondition(proof.width == master.width && proof.height == master.height)
            }
        }
    }

    private func testBitmaps() throws {
        let w = 514, h = 514
        let rgb: [UInt16] = (0..<(w * h * 3)).map { [UInt16(65535), 33281, 1025][$0 % 3] }
        let image = RenderedImage(rgb: rgb, width: w, height: h)
        for bits in [8, 16] {
            let url = directory.appendingPathComponent("image-\(bits).png")
            try ImageExport.write(image.cgImage(bits: bits), to: url, as: .png)
            let loaded = try Invert.planes(url)
            let single = try Invert.planes(url, channel: 1)
            precondition(single.p.count == 1 && single.p[0] == loaded.p[1])
            for c in 0..<3 {
                let expected = bits == 8 ? Float(rgb[c] >> 8) / 255 : Float(rgb[c]) / 65535
                precondition(abs(loaded.p[c][0] - expected) < 1e-6, "Unexpected PNG sample order")
            }
            if bits == 16 {
                let small = try Master.load(url, maxEdge: 1)
                precondition(small.width == 1 && small.planes[0] == [65535] && small.planes[1] == [33281])
            }
        }
        let numbers = (0..<18).map { UInt16($0) }
        let grid = RenderedImage(rgb: numbers, width: 3, height: 2)
        let right = grid.rotated(by: 1)
        precondition(right.width == 2 && right.height == 3)
        precondition(stride(from: 0, to: 18, by: 3).map { right.rgb[$0] } == [9, 0, 12, 3, 15, 6])
        precondition(right.rotated(by: -1).rgb == numbers)
        precondition(grid.rotated(by: 2).rotated(by: 2).rgb == numbers)
    }

    /// The fast path is optional on systems whose ImageIO writer uses a
    /// different TIFF layout. A differently named copy always uses ImageIO.
    private func testMappedMaster() throws {
        let w = 1493, h = 907
        let rgb = (0..<(w * h * 3)).map { UInt16(truncatingIfNeeded: $0 &* 0xB77D) }
        let cached = directory.appendingPathComponent("mapping.ntg.tif")
        let reference = directory.appendingPathComponent("mapping.tif")
        try Invert.writeMaster(rgb, w: w, h: h, to: cached)
        try FileManager.default.copyItem(at: cached, to: reference)
        // Compare both capture workflows against a forced ImageIO decode.
        let fast = try BitmapCapture(reference)
        let fallback = try BitmapCapture(decoding: reference)
        for channel: Int? in [nil, 0, 1, 2] {
            precondition(fast.planes(channel: channel) == fallback.planes(channel: channel))
        }
        for mono in [false, true] {
            let base = [0.24, 0.38, 0.73]
            precondition(fast.inverted(mono: mono, base: base).rgb == fallback.inverted(mono: mono, base: base).rgb)
        }
        let compressed = directory.appendingPathComponent("compressed.tiff")
        let dest = CGImageDestinationCreateWithURL(compressed as CFURL,
            UTType.tiff.identifier as CFString, 1, nil)!
        let image = try RenderedImage(rgb: rgb, width: w, height: h).cgImage(bits: 16)
        CGImageDestinationAddImage(dest, image, [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]
        ] as CFDictionary)
        precondition(CGImageDestinationFinalize(dest))
        let decoded = try BitmapCapture(compressed)
        precondition(decoded.planes(channel: nil) == fallback.planes(channel: nil))
        let gate = Invert.Border(left: 24, top: 12, right: 16, bottom: 29)
        for edge: Int? in [nil, 1400, 480, 1] {
            for crop: Invert.Border? in [nil, gate] {
                let decoded = try Master.load(reference, maxEdge: edge, frame: gate, crop: crop)
                let mapped = try Master.load(cached, maxEdge: edge, frame: gate, crop: crop)
                precondition(decoded.planes == mapped.planes && decoded.ends == mapped.ends)
                precondition(decoded.width == mapped.width && decoded.height == mapped.height)
            }
        }
        if MappedRGB16TIFF(cached) != nil {
            var damaged = try Data(contentsOf: cached)
            damaged.removeLast(damaged.count - (8 + w * h * 6 + 50))
            try damaged.write(to: cached)
            precondition(MappedRGB16TIFF(cached) == nil, "Reject an incomplete TIFF directory")
            damaged[4] = 255
            try damaged.write(to: cached)
            precondition(MappedRGB16TIFF(cached) == nil, "Reject an out-of-bounds directory")
        }
    }

    private func testStatistics() {
        for count in [1, 2, 3, 19, 256, 321, 2000, 7001, 131072, 131073, 180000] {
            let values = (0..<count).map { (i: Int) -> Float in
                switch count {
                case 131072: return i.isMultiple(of: 2) ? 0.142 : 1.45
                case 131073: return Float((i * 827) % 131073) / 131073
                case 180000: return Float((i * 773) % 180000) / 180000 - 0.5
                default: return Float((i * 59 + i % 7) % 131) / 130
                }
            }
            let sorted = values.sorted()
            for q in [0.0, 0.5, 20, 25, 50, 99.98, 100] {
                var scratch = values
                let at = q / 100 * Double(count - 1), index = Int(at)
                let fraction = at - Double(index)
                let expected = Double(sorted[index]) * (1 - fraction)
                    + Double(sorted[min(index + 1, count - 1)]) * fraction
                precondition(OrderStatistics.percentile(&scratch, q) == expected)
            }
        }
    }
}
