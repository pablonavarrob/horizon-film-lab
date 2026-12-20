import Foundation

/// Immutable Cineon samples and their measurements, at preview or export resolution.
struct Master: Sendable {
    let url: URL
    let width: Int, height: Int
    /// Planar 16-bit Cineon code, one array per channel.
    let planes: [[UInt16]]

    /// Statistics and scopes use the same border at this resolution.
    let frameMask: Invert.Border?

    /// Shared black and white points and large-area transmission density (LATD).
    let ends: (lo: Double, hi: Double, latd: Double)

    /// The frame's LATD, as the tile readout. Now the number that actually
    /// places the exposure rather than a second statistic measured beside it.
    var autoLight: Double { ends.latd }

    // MARK: - Statistics

    static func u16(_ v: Double) -> UInt16 {
        UInt16(min(max(v * 65535.0 + 0.5, 0), 65535))
    }

    /// LATD averages transmitted light. Decode each histogram bin once.
    static let binTransmittance: [Double] = (0..<4096).map { b in
        let code10 = (Double(b) / 4095.0) * Paper.maxCode
        return pow(10.0, -(code10 - Paper.codeOffset) / Paper.codeSlope)
    }

    /// Measure the masked preview. A 3×3 mean limits the influence of dust and
    /// grain. Pool channels to preserve deliberate colour casts such as sunsets.
    static func measureEnds(_ planes: [[UInt16]], width: Int, height: Int,
                            mask frameMask: Invert.Border?)
        -> (lo: Double, hi: Double, latd: Double) {
        let src = planes, w = width, h = height
        let box = (frameMask ?? .init()).inner(w: w, h: h, least: 1)
        let shave = max(8, Int(0.0025 * Double(min(w, h))))
        let x0 = box.x0 + shave, y0 = box.y0 + shave
        let x1 = box.x1 - 1 - shave, y1 = box.y1 - 1 - shave
        guard x1 - x0 > 32, y1 - y0 > 32 else { return (0, 1, 0.5) }

        let bins = 4096
        let sx = max(1, (x1 - x0) / 700), sy = max(1, (y1 - y0) / 700)
        // Channels write separate histograms. Accumulate column sums once
        // when visiting adjacent pixels, without rounding the 3×3 box early.
        var hist = [Int](repeating: 0, count: bins * 3)
        hist.withUnsafeMutableBufferPointer { counts in
            // Each synchronous worker writes a distinct channel.
            nonisolated(unsafe) let start = counts.baseAddress!
            DispatchQueue.concurrentPerform(iterations: 3) { channel in
                let table = start + channel * bins
                src[channel].withUnsafeBufferPointer { samples in
                    let plane = samples.baseAddress!
                    for y in stride(from: y0 + 1, to: y1, by: sy) {
                        let row = plane + y * w
                        func column(_ x: Int) -> Int {
                            Int(row[x - w]) + Int(row[x]) + Int(row[x + w])
                        }
                        var left = column(x0), centre = column(x0 + 1)
                        for x in stride(from: x0 + 1, to: x1, by: sx) {
                            if sx != 1 {
                                left = column(x - 1)
                                centre = column(x)
                            }
                            let right = column(x + 1)
                            let mean = (left + centre + right) / 9
                            if mean > 0 && mean < 65535 { table[mean >> 4] += 1 }
                            left = centre
                            centre = right
                        }
                    }
                }
            }
        }
        var count = 0
        for bin in 0..<bins {
            hist[bin] += hist[bin + bins] + hist[bin + 2 * bins]
            count += hist[bin]
        }
        guard count > 300 else { return (0, 1, 0.5) }
        func pct(_ q: Double) -> Double {
            let want = max(1, Int(q * Double(count)))
            var acc = 0
            for b in 0..<4096 { acc += hist[b]; if acc >= want { return Double(b) / 4095 } }
            return 1
        }
        let lo = pct(0.0002), hi = pct(0.9998)
        guard hi > lo + 1e-4 else { return (0, 1, 0.5) }

        var flux = 0.0
        for b in 0..<4096 where hist[b] != 0 {
            flux += Double(hist[b]) * Master.binTransmittance[b]
        }
        guard flux > 0 else { return (lo, hi, (lo + hi) / 2) }
        let latdD = -log10(flux / Double(count))
        let latd = (latdD * Paper.codeSlope + Paper.codeOffset) / Paper.maxCode
        return (lo, hi, latd)
    }

    /// Higher negative density gives the paper less exposure and a lighter print.
    @inline(__always)
    static func directExposure(_ v: Double, span: Double = Paper.directSpan) -> Double {
        Paper.midGreyLogE + (0.5 - v) * span
    }

    static let directToneSlope = 0.25

    /// Shared order for printing and roll correction. Stretch, expose, shape, balance.
    @inline(__always)
    static func curveValue(_ x: Double, lo: Double, hi: Double, gamma: Double,
                           aim: Double, slopes: (lo: Double, hi: Double),
                           offset: Double, shoulder: Bool = false,
                           kneeHigh: Double = Paper.kneeHigh,
                           kneeLow: Double = Paper.kneeLow) -> Double {
        var v = min(max((x - lo) / max(hi - lo, 1e-4), 0), 1)
        if gamma != 1 { v = pow(v, gamma) }
        v = tone(v, aim: aim, lo: slopes.lo, hi: slopes.hi, shoulder: shoulder,
                 kneeHigh: kneeHigh, kneeLow: kneeLow)
        return min(max(v + offset, 0), 1)
    }

    /// Evaluate a single triple in linear sRGB for metering and colour correction.
    static func outLinear(_ v: (Double, Double, Double),
                          icc: ICCOnly.Transform?, lut: PrintLUT?,
                          span: Double,
                          crossoverHigh: Double = Paper.crossoverHigh,
                          crossoverShadow: Double = Paper.crossoverShadow)
        -> (Double, Double, Double) {
        let r = Float(min(max(v.0, 0), 1))
        let g = Float(min(max(v.1, 0), 1))
        let b = Float(min(max(v.2, 0), 1))
        var o: (Float, Float, Float)
        if let icc { o = icc.srgb((r, g, b)) }
        else if let lut {
            let s = lut.sample(r, g, b)
            o = (PrintLUT.toSRGB(s.0), PrintLUT.toSRGB(s.1), PrintLUT.toSRGB(s.2))
        } else {
            o = (Float(Paper.transfer(directExposure(Double(r), span: span), channel: 0,
                                     crossoverHigh: crossoverHigh, crossoverShadow: crossoverShadow)),
                 Float(Paper.transfer(directExposure(Double(g), span: span), channel: 1,
                                     crossoverHigh: crossoverHigh, crossoverShadow: crossoverShadow)),
                 Float(Paper.transfer(directExposure(Double(b), span: span), channel: 2,
                                     crossoverHigh: crossoverHigh, crossoverShadow: crossoverShadow)))
        }
        return (Paper.srgbDecode(Double(o.0)), Paper.srgbDecode(Double(o.1)),
                Paper.srgbDecode(Double(o.2)))
    }

    /// Solve for the neutral input that prints at the target luminance.
    static func aimValue(icc: ICCOnly.Transform?, lut: PrintLUT?,
                         span: Double, crossoverHigh: Double = Paper.crossoverHigh,
                         crossoverShadow: Double = Paper.crossoverShadow) -> Double {
        func lum(_ v: Double) -> Double {
            let o = outLinear((v, v, v), icc: icc, lut: lut, span: span,
                              crossoverHigh: crossoverHigh, crossoverShadow: crossoverShadow)
            return Paper.lumaW.0 * o.0 + Paper.lumaW.1 * o.1 + Paper.lumaW.2 * o.2
        }
        var lo = 0.02, hi = 0.98
        for _ in 0..<26 {
            let m = (lo + hi) / 2
            if lum(m) < Paper.printAim { lo = m } else { hi = m }
        }
        return (lo + hi) / 2
    }

    /// Map the measured density onto the requested aim using v^gamma = target.
    func autoGamma(_ term: Terminator, _ edit: Edit) -> Double {
        let span = max(ends.hi - ends.lo, 1e-4)
        let v = min(max((ends.latd - ends.lo) / span, 0.02), 0.98)
        let g = log(Master.aimTarget(term, edit)) / log(v)
        return g.isFinite && g > 0 ? g : 1
    }

    static func aimTarget(_ term: Terminator, _ edit: Edit) -> Double {
        let aim = min(max(term.aim, 0.02), 0.98)
        let t = aim * pow(10.0, -Double(edit.density) * Paper.densStep)
        return min(max(t, 1e-4), 0.999)
    }

    static let cmyUnit = Paper.cmyStep * Paper.codeSlope / Paper.maxCode

    /// Printer light adjustments are additive in code space after tone shaping.
    static func cmyOffsets(_ edit: Edit) -> (Double, Double, Double) {
        let u = cmyUnit
        return (-(Double(edit.cyan) + edit.autoCyan) * u,
                -(Double(edit.magenta) + edit.autoMagenta) * u,
                -(Double(edit.yellow) + edit.autoYellow) * u)
    }

    /// Contrast pivots about the exposure aim, separately above and below it.
    static func toneSlopes(_ edit: Edit,
                           newCurve: Bool = true) -> (lo: Double, hi: Double) {
        // A saved Soft 3 retains its meaning across curve modes. Snapshot
        // this choice instead of consulting a mutable app-wide range.
        let base = 1 + Paper.gradationStep * Double(min(max(edit.gradation, -3), newCurve ? 3 : 2))
        func side(_ g: Paper.Grade) -> Double {
            max(base * (1 + directToneSlope * Paper.gradeAmount(g)), 0.05)
        }
        return (lo: side(edit.shadow), hi: side(edit.high))
    }

    /// External models can clip highlights. The built-in paper has its own shoulder.
    @inline(__always)
    static func tone(_ v: Double, aim: Double, lo kLo: Double, hi kHi: Double,
                     shoulder: Bool = false,
                     kneeHigh: Double = Paper.kneeHigh,
                     kneeLow: Double = Paper.kneeLow) -> Double {
        let s = aim + (v - aim) * (v > aim ? kHi : kLo)
        guard shoulder else { return min(max(s, 0), 1) }
        let hiK = aim + kneeHigh * (1 - aim)
        let loK = aim - kneeLow * aim
        if s > hiK, hiK < 1 { return hiK + (1 - hiK) * (1 - exp(-(s - hiK) / (1 - hiK))) }
        if s < loK, loK > 0 { return loK * exp((s - loK) / loK) }
        return min(max(s, 0), 1)
    }

    /// Snapshot the print model and all its settings before starting a background job.
    struct Terminator {
        let icc: ICCOnly.Transform?
        let lut: PrintLUT?
        let mono: Bool
        let aim: Double
        /// Contrast curve mode, snapshotted for the same reason as the rest.
        let newCurve: Bool
        let span: Double
        let kneeHigh: Double
        let kneeLow: Double
        let crossoverHigh: Double
        let crossoverShadow: Double

        var clampsHard: Bool { icc != nil || lut != nil }

        init(icc: ICCOnly.Transform?, lut: PrintLUT?, mono: Bool,
             newCurve: Bool = true, span: Double = Paper.directSpan,
             kneeHigh: Double = Paper.kneeHigh, kneeLow: Double = Paper.kneeLow,
             crossoverHigh: Double = Paper.crossoverHigh,
             crossoverShadow: Double = Paper.crossoverShadow) {
            self.icc = icc; self.lut = lut; self.mono = mono
            self.newCurve = newCurve; self.span = span
            self.kneeHigh = kneeHigh; self.kneeLow = kneeLow
            self.crossoverHigh = crossoverHigh; self.crossoverShadow = crossoverShadow
            self.aim = Master.aimValue(icc: icc, lut: lut, span: span,
                                      crossoverHigh: crossoverHigh, crossoverShadow: crossoverShadow)
        }
        /// Read the globals. Call on the main actor, then hand the value over.
        static var current: Terminator {
            Terminator(icc: Paper.outputICC, lut: Paper.printLUT,
                       mono: Paper.monochrome, newCurve: Paper.newCurve,
                       span: Paper.directSpan)
        }
    }

    /// Synchronous, non-overlapping ranges. A caller sharing an output
    /// pointer across workers can only write the range it receives.
    @inline(__always)
    static func bands(_ n: Int, _ body: @Sendable (Int, Int) -> Void) {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        guard n > 64_000, cores > 1 else { body(0, n); return }
        let k = min(cores, 8)
        let per = (n + k - 1) / k
        DispatchQueue.concurrentPerform(iterations: k) { i in
            let lo = i * per, hi = min(n, lo + per)
            if lo < hi { body(lo, hi) }
        }
    }

}

struct Err: LocalizedError {
    let msg: String
    init(_ m: String) { msg = m }
    var errorDescription: String? { msg }
}
