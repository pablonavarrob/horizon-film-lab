import Accelerate
import Foundation
import ImageIO

/// Decode captures, measure film density and encode Cineon values.
enum Invert {
    enum Layout: String, Sendable {
        case mono3, rgb3, rgb1, mono1

        var threeShot: Bool { self == .mono3 || self == .rgb3 }
        var monoFiles: Bool { self == .mono1 || self == .mono3 }
    }

    // MARK: - Capture loading

    /// Read uncorrected counts. A three-shot RGB rig only needs one
    /// channel from each file, so avoid allocating six unused planes.
    static func planes(_ url: URL, channel: Int? = nil) throws -> (p: [[Float]], w: Int, h: Int) {
        if let channel, !(0...2).contains(channel) { throw Err("Invalid colour channel") }
        if CaptureDecoder.isRAW(url) { return try CaptureDecoder.planes(url, channel: channel) }
        let bitmap = try BitmapCapture(url)
        return (bitmap.planes(channel: channel), bitmap.w, bitmap.h)
    }

    /// One frame as three density-ready count planes, following the layout.
    static func frame(_ urls: [URL], layout: Layout,
                      cancellation: (() -> Bool)? = nil) throws -> (p: [[Float]], w: Int, h: Int) {
        if cancellation?() == true { throw Err("inversion cancelled") }
        if urls.count == 1 {
            let (p, w, h) = try planes(urls[0], channel: layout == .mono1 ? 0 : nil)
            if layout == .mono1 || p.count == 1 {
                // B&W: one density channel, replicated. The paper curve and the
                // printer lights then work unchanged and the print is neutral by
                // construction; Density and the gradation columns do the work.
                return ([p[0], p[0], p[0]], w, h)
            }
            return (p, w, h)
        }
        guard urls.count == 3 else { throw Err("expected 1 or 3 captures, got \(urls.count)") }
        var out: [[Float]] = []
        var W = 0, H = 0
        for (i, u) in urls.enumerated() {
            if cancellation?() == true { throw Err("inversion cancelled") }
            let (p, w, h) = try planes(u, channel: layout == .rgb3 ? i : nil)
            if i == 0 { W = w; H = h } else if w != W || h != H {
                throw Err("captures differ in size")
            }
            if p.count == 1 { out.append(p[0]) }
            else {
                // mono sensor written as RGB: average the identical channels
                var m = [Float](repeating: 0, count: w * h)
                let n = vDSP_Length(w * h)
                var third = Float(1.0 / 3.0)
                m.withUnsafeMutableBufferPointer { d in
                    p[0].withUnsafeBufferPointer { a in
                        p[1].withUnsafeBufferPointer { b in
                            vDSP_vadd(a.baseAddress!, 1, b.baseAddress!, 1,
                                      d.baseAddress!, 1, n)
                        }
                    }
                    p[2].withUnsafeBufferPointer { c in
                        vDSP_vadd(d.baseAddress!, 1, c.baseAddress!, 1,
                                  d.baseAddress!, 1, n)
                    }
                    vDSP_vsmul(d.baseAddress!, 1, &third, d.baseAddress!, 1, n)
                }
                out.append(m)
            }
        }
        return (out, W, H)
    }

    /// Downsample the pooled-base probe with 2×2 box means.
    static func halve(_ p: [[Float]], _ w: Int, _ h: Int) -> (p: [[Float]], w: Int, h: Int) {
        let ow = w / 2, oh = h / 2
        var out = [[Float]](repeating: [Float](repeating: 0, count: ow * oh), count: p.count)
        for c in 0..<p.count {
            for y in 0..<oh {
                for x in 0..<ow {
                    let a = p[c][(y * 2) * w + x * 2], b = p[c][(y * 2) * w + x * 2 + 1]
                    let d = p[c][(y * 2 + 1) * w + x * 2], e = p[c][(y * 2 + 1) * w + x * 2 + 1]
                    out[c][y * ow + x] = (a + b + d + e) / 4
                }
            }
        }
        return (out, ow, oh)
    }

    /// Pixel dimensions from the header, without decoding the image.
    static func imageSize(_ url: URL) -> (w: Int, h: Int)? {
        if CaptureDecoder.isRAW(url) { return CaptureDecoder.imageSize(url) }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let d = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = d[kCGImagePropertyPixelWidth] as? Int,
              let h = d[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    /// Files whose name marks them as a flat/LCC rather than a frame.
    static func isLCC(_ url: URL) -> Bool {
        let n = url.deletingPathExtension().lastPathComponent.lowercased()
        return n.hasPrefix("lcc") || n.hasPrefix("flat") || n.hasPrefix("blank")
            || n.contains("_lcc") || n.contains("_flat")
    }

    // MARK: - Density

    /// Convert linear counts to absolute optical density in place. The
    /// optional response is a flat field with dark current already removed.
    static func densityInPlace(_ out: inout [[Float]], dark: [[Float]]?,
                               response: [[Float]]?) {
        for c in 0..<3 {
            let n = out[c].count
            // Each band modifies its own contiguous range of one channel.
            out[c].withUnsafeMutableBufferPointer { pixels in
                nonisolated(unsafe) let start = pixels.baseAddress!
                Master.bands(n) { first, last in
                    var lo: Float = 1e-6, hi = Float.greatestFiniteMagnitude
                    var sign: Float = -1
                    for i in stride(from: first, to: last, by: 16384) {
                        var count = Int32(min(last - i, 16384))
                        let length = vDSP_Length(count), x = start + i
                        if let dark {
                            dark[c].withUnsafeBufferPointer { d in
                                vDSP_vsub(d.baseAddress! + i, 1, x, 1, x, 1, length)
                            }
                        }
                        if let response {
                            response[c].withUnsafeBufferPointer { r in
                                vDSP_vdiv(r.baseAddress! + i, 1, x, 1, x, 1, length)
                            }
                        }
                        vDSP_vclip(x, 1, &lo, &hi, x, 1, length)
                        vvlog10f(x, x, &count)
                        vDSP_vsmul(x, 1, &sign, x, 1, length)
                    }
                }
            }
        }
    }

    /// Copying wrapper, for the probe paths that still need their input after.
    static func density(_ counts: [[Float]], dark: [[Float]]?,
                        response: [[Float]]?) -> [[Float]] {
        var out = counts
        densityInPlace(&out, dark: dark, response: response)
        return out
    }

    static func median(_ values: [Float]) -> Double {
        var samples = values
        return OrderStatistics.percentile(&samples, 50)
    }

    /// Preserve the sampling interval used in the fallback base estimate.
    static func step(_ n: Int, _ target: Int = 400_000) -> Int {
        max(1, n / target)
    }

    // MARK: - Calibration

    /// Measure the film rebate outside the picture, excluding saturated
    /// light and opaque carrier.
    static func estimateBase(_ D: [[Float]], w: Int, h: Int, border: Border,
                             clipAt: Double) -> [Double]? {
        guard !border.isEmpty else { return nil }
        let ceiling = Float(clipAt * 0.98)
        let red = D[0], green = D[1], blue = D[2]
        let capacity = w * h - (w - border.left - border.right) * (h - border.top - border.bottom)
        // Revisit just the border when selecting the final samples. Keeping
        // a pixel index and a second selection index per sample would cost
        // 16 bytes per pixel on top of the density buffers.
        func visitBorder(_ visit: (Float, Float, Float, Float) -> Void) {
            func sample(_ range: Range<Int>) {
                for i in range {
                    let r = red[i], g = green[i], b = blue[i]
                    guard min(r, min(g, b)) > satFloor else { continue }
                    let mean = (r + g + b) / 3
                    if mean < ceiling { visit(r, g, b, mean) }
                }
            }
            for y in 0..<h {
                let row = y * w
                if y < border.top || y >= h - border.bottom {
                    sample(row..<(row + w))
                } else {
                    sample(row..<(row + border.left))
                    sample((row + w - border.right)..<(row + w))
                }
            }
        }

        var neutral: [Float] = []
        neutral.reserveCapacity(capacity)
        visitBorder { _, _, _, mean in neutral.append(mean) }
        guard neutral.count > 2000 else { return nil }
        // Bare light past the film edge can be thinner than the film. Use
        // the mode of the lowest quartile to separate those populations.
        let bins = 3000, top = 6.0
        let lowCut = Float(OrderStatistics.percentile(&neutral, 25))
        var hist = [Int](repeating: 0, count: bins)
        for v in neutral where v <= lowCut {
            let k = Int((Double(v) / top) * Double(bins))
            if k >= 0 && k < bins { hist[k] += 1 }
        }
        // Box-smooth so a spiky histogram cannot pick a single noise bin.
        let win = 25
        var best = 0, bestSum = -1, running = 0
        for k in 0..<bins {
            running += hist[k]
            if k >= win { running -= hist[k - win] }
            if running > bestSum { bestSum = running; best = max(0, k - win / 2) }
        }
        let centre = Float((Double(best) + 0.5) / Double(bins) * top)
        var r: [Float] = [], g: [Float] = [], b: [Float] = []
        r.reserveCapacity(neutral.count)
        g.reserveCapacity(neutral.count)
        b.reserveCapacity(neutral.count)
        func collect(_ matches: (Float) -> Bool) {
            visitBorder { red, green, blue, mean in
                guard matches(mean) else { return }
                r.append(red)
                g.append(green)
                b.append(blue)
            }
        }
        collect { abs($0 - centre) < 0.05 }
        if r.count < 500 {
            // A weak mode is unreliable. Use the thinnest fifth instead.
            let threshold = Float(OrderStatistics.percentile(&neutral, 20))
            r.removeAll(keepingCapacity: true)
            g.removeAll(keepingCapacity: true)
            b.removeAll(keepingCapacity: true)
            collect { $0 <= threshold }
        }
        let channels = [r, g, b]
        var base = [Double](repeating: 0, count: 3)
        base.withUnsafeMutableBufferPointer { output in
            nonisolated(unsafe) let result = output.baseAddress!
            DispatchQueue.concurrentPerform(iterations: 3) { c in
                result[c] = median(channels[c])
            }
        }
        return base
    }

    /// With no reliable rebate, use the thinnest 0.5% of sampled pixels.
    /// Reject a sample if even one channel is saturated.
    static func estimateBase(_ D: [[Float]], floor: Double) -> [Double] {
        let n = D[0].count
        var means: [Float] = []
        var indices: [Int] = []
        for i in stride(from: 0, to: n, by: step(n)) {
            let r = D[0][i], g = D[1][i], b = D[2][i]
            guard min(r, min(g, b)) > satFloor else { continue }
            means.append((r + g + b) / 3)
            indices.append(i)
        }
        guard means.count > 64 else { return [0, 0, 0] }
        var keep = means.indices.filter { Double(means[$0]) > floor }
        if keep.count < 1000 { keep = Array(means.indices) }
        var samples = keep.map { means[$0] }
        let threshold = OrderStatistics.percentile(&samples, 0.5)
        let selected = keep.filter { Double(means[$0]) <= threshold }
        return (0..<3).map { c in median(selected.map { D[c][indices[$0]] }) }
    }

}
