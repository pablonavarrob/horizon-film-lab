import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// ICC support: parsing an `mft2` A2B0 lookup, and rendering raw captures
// through a profile on its own.
//
// Two jobs use the `Transform` in here:
//
//  - `Paper.outputICC` -- the pipeline's terminator, in the same slot as a .cube
//    LUT: the levels stretch runs first and the profile supplies the transfer.
//    Where a profile built from positive scans belongs, and what the Print
//    Emulation menu loads.
//  - `--icc-only` below -- raw captures straight through a profile, no
//    inversion, no base, no stretch. Only correct for a profile built from RAW
//    NEGATIVES, which has the inversion baked in.
//
// `Transform.invertsTone` tells the two apart, and it matters: an emulation
// profile fed raw negatives renders a negative, sky dark and foliage pink.
enum ICCOnly {

    /// The A2B0 lookup of an `mft2` (16-bit) profile: three 1-D input curves,
    /// a cubic CLUT, three 1-D output curves.
    struct Transform: Sendable {
        let grid: Int
        let inTable: [[Float]]      // 3 x n
        let clut: [Float]           // grid^3 * 3
        let outTable: [[Float]]     // 3 x m
        let name: String
        /// Convert the profile's D50 XYZ result to display sRGB. The CLUT
        /// already encodes its white response, so no second scaling is needed.
        func srgb(_ rgb: (Float, Float, Float)) -> (Float, Float, Float) {
            let (X, Y, Z) = apply(rgb)
            // Bradford D50 -> D65: the ICC PCS is D50, sRGB is D65.
            let x = 0.9555766 * X - 0.0230393 * Y + 0.0631636 * Z
            let y = -0.0282895 * X + 1.0099416 * Y + 0.0210077 * Z
            let z = 0.0122982 * X - 0.0204830 * Y + 1.3299098 * Z
            var r = 3.2406 * x - 1.5372 * y - 0.4986 * z
            var g = -0.9689 * x + 1.8758 * y + 0.0415 * z
            var b = 0.0557 * x - 0.2040 * y + 1.0570 * z

            r = min(max(r, 0), 1)
            g = min(max(g, 0), 1)
            b = min(max(b, 0), 1)
            return (Paper.srgbEncode(r), Paper.srgbEncode(g), Paper.srgbEncode(b))
        }

        static func load(_ url: URL) throws -> Transform {
            let d = try Data(contentsOf: url)
            func u32(_ o: Int) -> Int {
                (Int(d[o]) << 24) | (Int(d[o+1]) << 16) | (Int(d[o+2]) << 8) | Int(d[o+3])
            }
            func u16(_ o: Int) -> Int { (Int(d[o]) << 8) | Int(d[o+1]) }
            guard d.count > 132 else { throw Err("\(url.lastPathComponent): too short for an ICC") }
            func tag(_ start: Int) -> String { String(decoding: d[start..<(start + 4)], as: UTF8.self) }
            let length = u32(0)
            guard tag(36) == "acsp", length >= 132, length <= d.count else {
                throw Err("\(url.lastPathComponent) has an invalid ICC header")
            }
            guard tag(16) == "RGB ", tag(20) == "XYZ " else {
                throw Err("\(url.lastPathComponent) needs RGB input and an XYZ profile connection space")
            }
            let tags = u32(128)
            guard tags <= (length - 132) / 12 else { throw Err("Truncated ICC tag table") }
            var off = 0, size = 0
            for i in 0..<tags {
                let p = 132 + i * 12
                if tag(p) == "A2B0" {
                    off = u32(p + 4)
                    size = u32(p + 8)
                    break
                }
            }
            guard off >= 132 + tags * 12, size >= 52, off + size <= length else {
                throw Err("\(url.lastPathComponent) has no complete A2B0 tag")
            }
            let end = off + size
            guard d[off] == 0x6D, d[off+1] == 0x66, d[off+2] == 0x74, d[off+3] == 0x32 else {
                throw Err("\(url.lastPathComponent): A2B0 is not mft2 (16-bit); only that form is handled")
            }
            let ins = Int(d[off + 8]), outs = Int(d[off + 9]), grid = Int(d[off + 10])
            guard ins == 3, outs == 3, grid > 1 else {
                throw Err("\(url.lastPathComponent): expected 3->3 with a CLUT")
            }
            // Validate BEFORE reading. `u16` subscripts Data directly, so a
            // truncated or hostile profile trapped -- the app died on open rather
            // than reporting an unreadable file.
            let n = u16(off + 48), m = u16(off + 50)
            guard n > 1, m > 1 else {
                throw Err("\(url.lastPathComponent): degenerate A2B0 curve tables")
            }
            guard off + 52 + 3 * n * 2 <= end else {
                throw Err("\(url.lastPathComponent): input curves truncated")
            }
            var p = off + 52
            func table(_ count: Int) -> [[Float]] {
                var t = [[Float]](repeating: [], count: 3)
                for c in 0..<3 {
                    t[c].reserveCapacity(count)
                    for k in 0..<count { t[c].append(Float(u16(p + (c * count + k) * 2)) / 65535) }
                }
                p += 3 * count * 2
                return t
            }
            let inT = table(n)
            let cells = grid * grid * grid * 3
            guard p + cells * 2 <= end else { throw Err("\(url.lastPathComponent): CLUT truncated") }
            var clut = [Float](); clut.reserveCapacity(cells)
            for k in 0..<cells { clut.append(Float(u16(p + k * 2)) / 65535) }
            p += cells * 2
            guard p + 3 * m * 2 <= end else {
                throw Err("\(url.lastPathComponent): output curves truncated")
            }
            let outT = table(m)
            return Transform(grid: grid, inTable: inT, clut: clut, outTable: outT,
                             name: url.deletingPathExtension().lastPathComponent)
        }

        /// A negative-input profile would invert a positive a second time.
        /// The direct --icc-only proof still accepts these profiles.
        static func loadPrint(_ url: URL) throws -> Transform {
            let profile = try load(url)
            guard !profile.invertsTone else {
                throw Err("\(profile.name) inverts negatives. Choose a profile for positive scans.")
            }
            return profile
        }

        /// Compare the Y values of a dark and a light neutral patch.
        var invertsTone: Bool {
            let lo = apply((0.05, 0.05, 0.05)).1
            let hi = apply((0.95, 0.95, 0.95)).1
            return lo > hi
        }

        @inline(__always)
        private func curve(_ t: [Float], _ v: Float) -> Float {
            let x = min(max(v, 0), 1) * Float(t.count - 1)
            let i = min(Int(x), t.count - 2)
            return t[i] + (t[i + 1] - t[i]) * (x - Float(i))
        }

        /// Device RGB (0..1) -> PCS XYZ, D50, already scaled out of u1Fixed15.
        ///
        /// Scalars throughout, no arrays. This allocated three `[Float]`/`[Int]`
        /// buffers PER PIXEL, which cost 425 ms of a 1292x970 redraw against
        /// 40 ms for the whole rest of the render -- the same heap-per-pixel
        /// fault that the tone path had.
        func apply(_ rgb: (Float, Float, Float)) -> (Float, Float, Float) {
            let g = grid - 1
            let gf = Float(g)
            let xr = min(max(curve(inTable[0], rgb.0), 0), 1) * gf
            let xg = min(max(curve(inTable[1], rgb.1), 0), 1) * gf
            let xb = min(max(curve(inTable[2], rgb.2), 0), 1) * gf
            let ir = min(Int(xr), g - 1), ig = min(Int(xg), g - 1), ib = min(Int(xb), g - 1)
            let fr = xr - Float(ir), fg = xg - Float(ig), fb = xb - Float(ib)
            // ICC.1 lut16Type: "the first input channel varies least rapidly".
            // This once had R as the FASTEST axis, an exact R/B transposition --
            // the red stop sign came out purple and the blue sky orange. Neutrals
            // are unaffected by that swap, which is why it survived every
            // grey-ramp check and only showed on a real frame.
            let rowB = 3, rowG = grid * 3, rowR = grid * grid * 3
            let base = ir * rowR + ig * rowG + ib * rowB
            var a0: Float = 0, a1: Float = 0, a2: Float = 0
            clut.withUnsafeBufferPointer { c in
                for dr in 0..<2 {
                    let wr = dr == 0 ? 1 - fr : fr
                    if wr == 0 { continue }
                    for dg in 0..<2 {
                        let wrg = wr * (dg == 0 ? 1 - fg : fg)
                        if wrg == 0 { continue }
                        for db in 0..<2 {
                            let w = wrg * (db == 0 ? 1 - fb : fb)
                            if w == 0 { continue }
                            let o = base + dr * rowR + dg * rowG + db * rowB
                            a0 += w * c[o]; a1 += w * c[o + 1]; a2 += w * c[o + 2]
                        }
                    }
                }
            }
            // u1Fixed15: 0x8000 is 1.0, so the encoded range tops out at 65535/32768.
            let s: Float = 65535.0 / 32768.0
            return (curve(outTable[0], a0) * s,
                    curve(outTable[1], a1) * s,
                    curve(outTable[2], a2) * s)
        }
    }

    /// How to scale our captures into the profile's expected input range.
    ///
    /// The profile's input curves are 2-point identity, so it consumes linear
    /// values directly and is therefore tied to the capture exposure it was
    /// built for. Ours differs, which is why raw input rendered at p50 ~25.
    /// Neither normalisation is knowable from the file; both are tested.
    enum Scale: String {
        case none        // raw, as captured
        case global      // one factor, so the brightest channel's base -> 0.95;
                         // keeps the orange mask for the profile to remove
        case perChannel  // each channel's base -> 0.95; removes the mask first
    }

    /// One frame of RAW captures through the profile alone, as an image.
    ///
    /// Split out of `render` so the editor can put it on screen. Everything the
    /// profile needs is here; none of the operator's corrections apply, because
    /// this path deliberately does not touch our own rendering at all.
    static func image(frame urls: [URL], layout: Invert.Layout,
                      transform t: Transform, maxEdge: Int?,
                      scale: Scale = .global, quiet: Bool = false) throws -> CGImage {
        var (p, w, h) = try Invert.frame(urls, layout: layout)
        if let maxEdge, max(w, h) > maxEdge {
            guard maxEdge > 0 else { throw Err("Maximum edge must be positive") }
            let target = BoxReduction(width: w, height: h, maxEdge: maxEdge)
            let f = target.factor, ow = target.width, oh = target.height
            var q = [[Float]](repeating: [Float](repeating: 0, count: ow * oh), count: 3)
            for c in 0..<3 {
                for y in 0..<oh {
                    for x in 0..<ow {
                        var s: Float = 0
                        for dy in 0..<target.blockHeight {
                            let start = (y * f + dy) * w + x * f
                            for dx in 0..<target.blockWidth { s += p[c][start + dx] }
                        }
                        q[c][y * ow + x] = s / Float(target.blockWidth * target.blockHeight)
                    }
                }
            }
            p = q; w = ow; h = oh
        }
        if scale != .none {
            // Film base = the least dense part of the negative = the largest
            // transmittance. Take it per channel from the frame itself.
            let D = Invert.density(p, dark: nil, response: nil)
            let base = Invert.estimateBase(D, floor: 0.0)
            let t = base.map { powf(10, -Float($0)) }            // base transmittance
            let gains: [Float]
            switch scale {
            case .perChannel: gains = t.map { 0.95 / max($0, 1e-4) }
            default:          let g = 0.95 / max(t.max() ?? 1, 1e-4); gains = [g, g, g]
            }
            if !quiet {
                print(String(format: "  base T [%.3f %.3f %.3f]  gains [%.2f %.2f %.2f]",
                             t[0], t[1], t[2], gains[0], gains[1], gains[2]))
            }
            for c in 0..<3 {
                var g = gains[c]
                p[c].withUnsafeMutableBufferPointer { x in
                    vDSP_vsmul(x.baseAddress!, 1, &g, x.baseAddress!, 1, vDSP_Length(x.count))
                }
            }
        }
        var px = [UInt8](repeating: 0, count: w * h * 3)
        let red = p[0], green = p[1], blue = p[2]
        px.withUnsafeMutableBufferPointer { pixels in
            nonisolated(unsafe) let dst = pixels.baseAddress!
            Master.bands(w * h) { start, end in
                for i in start..<end {
                    let (r, g, b) = t.srgb((red[i], green[i], blue[i]))
                    dst[i * 3] = UInt8(min(max(r * 255 + 0.5, 0), 255))
                    dst[i * 3 + 1] = UInt8(min(max(g * 255 + 0.5, 0), 255))
                    dst[i * 3 + 2] = UInt8(min(max(b * 255 + 0.5, 0), 255))
                }
            }
        }
        guard let prov = CGDataProvider(data: Data(px) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 24,
                                bytesPerRow: w * 3, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                provider: prov, decode: nil, shouldInterpolate: false,
                                intent: .defaultIntent) else { throw Err("cannot build image") }
        return img
    }

    /// 8-bit sRGB out of the profile, so PNG or JPEG and nothing else. This is
    /// deliberately not written as a 16-bit TIFF: it never had 16 bits in it.
    static func write(_ img: CGImage, to out: URL) throws {
        let type: UTType
        switch out.pathExtension.lowercased() {
        case "jpg", "jpeg": type = .jpeg
        case "png": type = .png
        default: throw Err("Choose JPEG or PNG for an ICC-only render")
        }
        try ImageExport.write(img, to: out, as: type)
    }

    static func render(frame urls: [URL], layout: Invert.Layout,
                       profile: URL, to out: URL, maxEdge: Int?,
                       scale: Scale = .global) throws {
        let t = try Transform.load(profile)
        let img = try image(frame: urls, layout: layout, transform: t,
                            maxEdge: maxEdge, scale: scale)
        try write(img, to: out)
        print("ICC-only: \(t.name)  \(t.grid)^3  ->  \(out.path)  \(img.width)x\(img.height)")
    }
}
