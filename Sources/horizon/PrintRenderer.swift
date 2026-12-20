import Foundation

extension Master {
    /// RA-4 acts independently on each channel. Include its transfer in the
    /// 16-bit table so each possible input is evaluated at most once per edit.
    /// ICC and 3D LUT transforms mix channels and must run after lookup.
    func render16(_ edit: Edit, _ term: Terminator = .current) -> [UInt16] {
        if let icc = term.icc {
            let codes = codeTable(edit, term) { value, _ in value }
            return apply(codes) { r, g, b in
                Self.quantize(icc.srgb((r, g, b)), mono: term.mono)
            }
        }
        if let lut = term.lut {
            let codes = codeTable(edit, term) { value, _ in value }
            return apply(codes) { r, g, b in
                let v = lut.sample(r, g, b)
                return Self.quantize((PrintLUT.toSRGB(v.0), PrintLUT.toSRGB(v.1),
                                      PrintLUT.toSRGB(v.2)), mono: term.mono)
            }
        }

        // Preserve both Float rounding points of the original pixel pipeline.
        @Sendable func paper(_ value: Float, _ channel: Int) -> Double {
            let exposure = Self.directExposure(Double(value), span: term.span)
            return Double(Float(Paper.transfer(exposure, channel: channel,
                                               crossoverHigh: term.crossoverHigh,
                                               crossoverShadow: term.crossoverShadow)))
        }

        if term.mono {
            let weights = [Paper.lumaW.0, Paper.lumaW.1, Paper.lumaW.2]
            let light = codeTable(edit, term) { value, c in
                weights[c] * Paper.srgbDecode(paper(value, c))
            }
            return apply(light) { r, g, b in
                let grey = Self.u16(Paper.srgbEncode(r + g + b))
                return (grey, grey, grey)
            }
        }
        let colours = codeTable(edit, term) { value, c in Self.u16(paper(value, c)) }
        return apply(colours) { ($0, $1, $2) }
    }

    private static func quantize(_ rgb: (Float, Float, Float), mono: Bool)
        -> (UInt16, UInt16, UInt16) {
        let (r, g, b) = (Double(rgb.0), Double(rgb.1), Double(rgb.2))
        if mono {
            let y = Paper.lumaW.0 * Paper.srgbDecode(r)
                  + Paper.lumaW.1 * Paper.srgbDecode(g)
                  + Paper.lumaW.2 * Paper.srgbDecode(b)
            let grey = u16(Paper.srgbEncode(y))
            return (grey, grey, grey)
        }
        return (u16(r), u16(g), u16(b))
    }

    private static let codeCount = Int(UInt16.max) + 1

    /// The stretch, exposure and tone curve are shared by all three channels.
    /// Values outside the measured range have identical clamped inputs.
    private func codeTable<T: Sendable>(_ edit: Edit, _ term: Terminator,
                              convert: @Sendable (Float, Int) -> T) -> [T] {
        let count = Self.codeCount
        let gamma = autoGamma(term, edit)
        let aim = Self.aimTarget(term, edit)
        let slopes = Self.toneSlopes(edit, newCurve: term.newCurve)
        let offsets = Self.cmyOffsets(edit)
        let shoulder = term.newCurve && term.clampsHard
        @Sendable func curve(_ code: Int) -> Double {
            Self.curveValue(Double(code) / 65535, lo: ends.lo, hi: ends.hi, gamma: gamma,
                            aim: aim, slopes: slopes, offset: 0, shoulder: shoulder,
                            kneeHigh: term.kneeHigh, kneeLow: term.kneeLow)
        }
        @Sendable func channels(_ value: Double) -> (T, T, T) {
            (convert(Float(min(max(value + offsets.0, 0), 1)), 0),
             convert(Float(min(max(value + offsets.1, 0), 1)), 1),
             convert(Float(min(max(value + offsets.2, 0), 1)), 2))
        }
        let low = channels(curve(0)), high = channels(curve(count - 1))
        let start = Int(ends.lo * 65535), end = Int(ceil(ends.hi * 65535))
        return [T](unsafeUninitializedCapacity: 3 * count) { buffer, initialized in
            nonisolated(unsafe) let dst = buffer.baseAddress!
            Self.bands(count) { first, last in
                for i in first..<last {
                    let values = i < start ? low : (i > end ? high : channels(curve(i)))
                    (dst + i).initialize(to: values.0)
                    (dst + count + i).initialize(to: values.1)
                    (dst + 2 * count + i).initialize(to: values.2)
                }
            }
            initialized = 3 * count
        }
    }

    private func apply<T: Sendable>(_ table: [T], pixel: @Sendable (T, T, T) -> (UInt16, UInt16, UInt16)) -> [UInt16] {
        let n = width * height, count = Self.codeCount
        let red = planes[0], green = planes[1], blue = planes[2]
        return [UInt16](unsafeUninitializedCapacity: n * 3) { buffer, initialized in
            nonisolated(unsafe) let dst = buffer.baseAddress!
            Self.bands(n) { first, last in
                for i in first..<last {
                    let rgb = pixel(table[Int(red[i])], table[count + Int(green[i])],
                                    table[2 * count + Int(blue[i])])
                    dst[3 * i] = rgb.0
                    dst[3 * i + 1] = rgb.1
                    dst[3 * i + 2] = rgb.2
                }
            }
            initialized = n * 3
        }
    }
}
