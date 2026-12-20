import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension Invert {
    // MARK: - Border diagnostics

    /// Diagnostic overlay. Red marks the sampled border, orange the
    /// possible remaining base inside it, magenta clipped channels and
    /// blue opaque pixels. The green rectangle shows the detected frame.
    static func writeBorderDebug(_ D: [[Float]], w: Int, h: Int, base: [Double],
                                 border: Border, clipAt: Double, to url: URL,
                                 maxEdge: Int = 900) {
        let st = max(1, max(w, h) / maxEdge)
        let ow = w / st, oh = h / st
        guard ow > 8, oh > 8 else { return }
        var rgb = [UInt8](repeating: 0, count: ow * oh * 3)
        let bm = Float((base[0] + base[1] + base[2]) / 3)
        let ceil = Float(clipAt * 0.98)
        // Scale the positive by the frame's own range so it is always legible.
        let span: Float = 1.2

        for oy in 0..<oh {
            let sy = oy * st
            let outsideRow = sy < border.top || sy >= h - border.bottom
            for ox in 0..<ow {
                let sx = ox * st
                let i = sy * w + sx
                let d = (D[0][i] + D[1][i] + D[2][i]) / 3
                let dn = max(d - bm, 0)
                // Rough positive: more negative density = brighter scene.
                var v = Int(min(max(dn / span, 0), 1) * 235) + 10
                let outside = outsideRow || sx < border.left || sx >= w - border.right
                let atBase = dn < 0.06          // indistinguishable from film base
                let atCeil = d >= ceil          // carrier, or sensor floor
                // MAGENTA, and it wins over every other class: a channel at or
                // below the saturation floor is destroyed, and destroyed data must
                // not be drawn as though it were a reading. Rendered as ordinary
                // rebate, a clipped band at the film edge looked exactly like a
                // good base sample -- which is what it was being used as.
                let blown = min(D[0][i], min(D[1][i], D[2][i])) <= satFloor
                var r = v, g = v, b = v
                if blown {
                    r = 255; g = 0; b = 220
                } else if outside {
                    if atCeil { r = 30; g = 30; b = 200 }
                    else { r = min(255, v / 2 + 140); g = v / 4; b = v / 4 }
                } else if atCeil {
                    r = 60; g = 60; b = 230
                } else if atBase {
                    r = 245; g = 150; b = 20     // orange: base level, inside the frame
                }
                // Frame edge in green.
                let edge = abs(sx - border.left) < st * 2
                    || abs(sx - (w - 1 - border.right)) < st * 2
                    || abs(sy - border.top) < st * 2
                    || abs(sy - (h - 1 - border.bottom)) < st * 2
                if edge && !outside { r = 40; g = 255; b = 40 }
                let o = (oy * ow + ox) * 3
                rgb[o] = UInt8(r); rgb[o + 1] = UInt8(g); rgb[o + 2] = UInt8(b)
                v = 0
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let bytes = rgb.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let prov = CGDataProvider(data: bytes as CFData),
              let img = CGImage(width: ow, height: oh, bitsPerComponent: 8,
                                bitsPerPixel: 24, bytesPerRow: ow * 3, space: cs,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                provider: prov, decode: nil, shouldInterpolate: false,
                                intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL,
                            UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, img,
            [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        _ = CGImageDestinationFinalize(dest)
    }

    /// Re-measure carrier geometry without rewriting any cached master.
    @discardableResult
    static func analyzeCarrier(dir: URL, layout: Layout, out: URL,
                               persist: Bool = true,
                               cancellation: (() -> Bool)? = nil,
                               progress: ((String) -> Void)? = nil,
                               recipe: Session? = nil) throws -> [String: Border] {
        guard var session = recipe ?? loadSession(beside: out) else {
            throw Err("cannot analyze carrier before this roll is inverted")
        }
        let files = try CaptureDecoder.files(in: dir).filter { !isLCC($0) }
        let groups = try group(files, layout: layout).frames
        if cancellation?() == true { throw Err("carrier analysis cancelled") }
        let flat = FlatField(files: session.lcc.map { URL(fileURLWithPath: $0) }, layout: layout)
        var samples: [String: CarrierMask.Sample] = [:]
        for (index, group) in groups.enumerated() {
            if cancellation?() == true { throw Err("carrier analysis cancelled") }
            let stem = captureStem(group)
            var (p, w, h) = try frame(group, layout: layout,
                                      cancellation: cancellation)
            let response = try flat?.response(width: w, height: h)
            densityInPlace(&p, dark: nil, response: response)
            samples[stem] = CarrierMask.sample(p, w: w, h: h)
            progress?("carrier analysis \(index + 1)/\(groups.count)")
        }
        guard samples.count == groups.count else {
            throw Err("capture names produce duplicate carrier samples")
        }
        if cancellation?() == true { throw Err("carrier analysis cancelled") }
        let result = CarrierMask.borders(samples: samples, detected: session.frameBorders)
        if !persist { return result }
        session.carrierBorders = result
        session.carrierMaskEnabled = true
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(session).write(to: sessionURL(beside: out), options: .atomic)
        return result
    }

    /// Re-read the saved roll recipe and render inspection PNGs. This runs the
    /// existing edge detector and Beta consensus without changing either one or
    /// writing a session, master, or manifest. `destination` is a parent folder;
    /// one uniquely named child is removed on any failure or cancellation.
    static func writeBorderDiagnostics(dir: URL, layout: Layout, out: URL,
                                       destination: URL,
                                       cancellation: (() -> Bool)? = nil,
                                       progress: ((String) -> Void)? = nil)
        throws -> CarrierDiagnostics.Report {
        guard CacheManifest.status(captures: dir, cache: out) == .complete else {
            throw Err("border diagnostics need a complete, current inverted roll")
        }
        let sessionPath = sessionURL(beside: out)
        let sessionBytes = try Data(contentsOf: sessionPath)
        let session = try JSONDecoder().decode(Session.self, from: sessionBytes)
        guard let manifest = session.sourceRecipe?.manifest ?? CacheManifest.read(cache: out),
              session.layout == layout.rawValue, manifest.layout == layout.rawValue else {
            throw Err("capture layout differs from the saved inversion recipe")
        }
        let sources = try CaptureDecoder.files(in: dir)
        let groups = try group(sources.filter { !isLCC($0) }, layout: layout).frames
        let names = groups.map(captureStem)
        guard Set(names) == Set(manifest.expected), names.count == manifest.expected.count else {
            throw Err("capture grouping differs from the saved cache recipe")
        }
        if cancellation?() == true { throw Err("border diagnostics cancelled") }

        // Use only the flat-field captures actually recorded as applied by the
        // inverter. A skipped flat is deliberately absent from Session.lcc.
        let flats = session.lcc.map { URL(fileURLWithPath: $0) }
        let flat = FlatField(files: flats, layout: layout)
        var samples: [String: CarrierMask.Sample] = [:]
        var ordinary: [String: Border] = [:]
        for (index, captures) in groups.enumerated() {
            if cancellation?() == true { throw Err("border diagnostics cancelled") }
            let stem = names[index]
            var (densityPlanes, w, h) = try frame(captures, layout: layout,
                                                   cancellation: cancellation)
            let response = try flat?.response(width: w, height: h)
            densityInPlace(&densityPlanes, dark: nil, response: response)
            ordinary[stem] = session.useBorder
                ? detectEdges(densityPlanes, w: w, h: h) : Border()
            samples[stem] = CarrierMask.sample(densityPlanes, w: w, h: h)
            progress?("analysing borders \(index + 1)/\(groups.count)")
        }
        guard samples.count == groups.count else {
            throw Err("capture names produce duplicate diagnostic samples")
        }
        let candidates = CarrierMask.borders(samples: samples, detected: ordinary)
        if cancellation?() == true { throw Err("border diagnostics cancelled") }
        guard try Data(contentsOf: sessionPath) == sessionBytes,
              CacheManifest.status(captures: dir, cache: out) == .complete else {
            throw Err("roll changed during border analysis; run diagnostics again")
        }

        let applicability: String
        if let pending = session.pendingCarrierMaskEnabled {
            applicability = "PREVIEW ONLY · Carrier mask requested \(pending ? "on" : "off"); full roll re-inversion required"
        } else if session.carrierMaskEnabled {
            applicability = "Beta analysis is applied to the saved cache · fresh evidence shown"
        } else {
            applicability = "PREVIEW ONLY · Carrier mask is off for the saved cache"
        }
        let sizeGroups = Dictionary(grouping: names) { name in
            let sample = samples[name]!
            return "\(sample.w)x\(sample.h)"
        }
        let orderedGroups = sizeGroups.values.map { $0.sorted() }
            .sorted { ($0.first ?? "") < ($1.first ?? "") }

        try FileManager.default.createDirectory(at: destination,
                                                withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let folder = destination.appendingPathComponent(
            "border-debug-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(8))",
            isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: folder) } }
        var products: [URL] = []
        for (index, members) in orderedGroups.enumerated() {
            if cancellation?() == true { throw Err("border diagnostics cancelled") }
            let url = folder.appendingPathComponent(
                String(format: "pooled-%03d.png", index + 1))
            try CarrierDiagnostics.overview(names: members, samples: samples,
                                            ordinary: ordinary, candidates: candidates,
                                            applicability: applicability, to: url)
            products.append(url)
            progress?("writing pooled border image \(index + 1)/\(orderedGroups.count)")
        }
        for (index, stem) in names.enumerated() {
            if cancellation?() == true { throw Err("border diagnostics cancelled") }
            guard let sample = samples[stem] else { continue }
            let safe = String(stem.replacingOccurrences(
                of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression).prefix(56))
            let url = folder.appendingPathComponent(
                String(format: "frame-%03d-%@.png", index + 1, safe.isEmpty ? "capture" : safe))
            let frame = CarrierDiagnostics.Frame(name: stem, sample: sample,
                ordinary: ordinary[stem] ?? Border(),
                candidate: candidates[stem] ?? Border(),
                applied: session.carrierMaskEnabled
                    ? (session.carrierBorders[stem] ?? Border()) : Border())
            try CarrierDiagnostics.frame(frame, applicability: applicability, to: url)
            products.append(url)
            progress?("writing frame border image \(index + 1)/\(names.count)")
        }
        if cancellation?() == true { throw Err("border diagnostics cancelled") }
        guard try Data(contentsOf: sessionPath) == sessionBytes,
              CacheManifest.status(captures: dir, cache: out) == .complete else {
            throw Err("roll changed while writing diagnostics; run again")
        }
        let preview = products[0]
        let candidateCount = candidates.count
        let evidence = candidateCount == 0
            ? "No additional opaque carrier met Beta consensus."
            : "Beta proposes supplemental statistics masks on \(candidateCount) of \(names.count) frame(s)."
        let summary = "\(names.count) frame(s), \(orderedGroups.count) capture size group(s). "
            + "\(evidence) \(applicability). The cyan ordinary detector and orange Beta candidate "
            + "affect measurements only. The original pixels remain intact."
        finished = true
        return CarrierDiagnostics.Report(preview: preview, files: products, summary: summary)
    }
}
