import Accelerate
import Foundation

/// Reuse the reference across frames. A mixed-size roll may require a
/// different resampling factor on each frame. Keep only the latest fit.
final class FlatField: @unchecked Sendable {
    struct AspectMismatch: LocalizedError {
        let reference: String
        let capture: String
        var errorDescription: String? {
            "The \(reference) flat field and \(capture) capture have different aspect ratios."
        }
    }

    private typealias Planes = (p: [[Float]], w: Int, h: Int)
    let files: [URL]
    private let layout: Invert.Layout
    private let lock = NSLock()
    private var original: Planes?
    private var fitted: Planes?

    init?(files: [URL], layout: Invert.Layout) {
        guard !files.isEmpty else { return nil }
        self.files = files
        self.layout = layout
    }

    func response(width w: Int, height h: Int) throws -> [[Float]] {
        lock.lock()
        defer { lock.unlock() }
        if let fitted, fitted.w == w, fitted.h == h { return fitted.p }
        if original == nil {
            let groups = try Invert.flatGroups(files, layout: layout)
            guard var flat = try Invert.loadLCC(groups, layout: layout) else {
                throw Err("Cannot read the selected flat field")
            }
            // Dark reference pixels can otherwise produce 0/0 in the divider.
            for c in flat.p.indices {
                flat.p[c].withUnsafeMutableBufferPointer { samples in
                    var floor: Float = 1e-6
                    vDSP_vthr(samples.baseAddress!, 1, &floor, samples.baseAddress!, 1, vDSP_Length(samples.count))
                }
            }
            original = flat
        }
        guard let flat = original else { throw Err("Missing flat-field reference") }
        if flat.w == w, flat.h == h { return flat.p }
        let sourceAspect = Double(w) / Double(h)
        guard abs(Double(flat.w) / Double(flat.h) - sourceAspect) <= 0.01 * sourceAspect else {
            throw AspectMismatch(reference: "\(flat.w)×\(flat.h)", capture: "\(w)×\(h)")
        }
        let pixels = Invert.rescale(flat.p, fromW: flat.w, fromH: flat.h, toW: w, toH: h)
        fitted = (pixels, w, h)
        return pixels
    }
}

extension Invert {
    // MARK: - LCC (flat field)

    static func loadLCC(_ groups: [[URL]], layout: Layout) throws
        -> (p: [[Float]], w: Int, h: Int)? {
        guard !groups.isEmpty else { return nil }
        var acc: [[Float]] = []
        var fw = 0, fh = 0
        for g in groups {
            let (p, w, h) = try frame(g, layout: layout)
            if fw == 0 { fw = w; fh = h }
            guard w == fw, h == fh else {
                throw Err("LCC flats differ in size: \(fw)x\(fh) vs \(w)x\(h)")
            }
            if acc.isEmpty { acc = p } else {
                for c in 0..<3 {
                    var one = Float(1)
                    acc[c].withUnsafeMutableBufferPointer { a in
                        p[c].withUnsafeBufferPointer { b in
                            vDSP_vsma(b.baseAddress!, 1, &one, a.baseAddress!, 1,
                                      a.baseAddress!, 1, vDSP_Length(a.count))
                        }
                    }
                }
            }
        }
        if groups.count > 1 {
            var n = Float(groups.count)
            for c in 0..<3 {
                acc[c].withUnsafeMutableBufferPointer { a in
                    vDSP_vsdiv(a.baseAddress!, 1, &n, a.baseAddress!, 1, vDSP_Length(a.count))
                }
            }
        }
        return (acc, fw, fh)
    }

    static func rescale(_ p: [[Float]], fromW: Int, fromH: Int,
                        toW: Int, toH: Int) -> [[Float]] {
        var out = [[Float]](repeating: [Float](repeating: 0, count: toW * toH),
                            count: p.count)
        let sx = Double(fromW) / Double(toW), sy = Double(fromH) / Double(toH)
        for c in 0..<p.count {
            p[c].withUnsafeBufferPointer { src in
                out[c].withUnsafeMutableBufferPointer { dst in
                    for y in 0..<toH {
                        let fy = min(Double(fromH) - 1, max(0, (Double(y) + 0.5) * sy - 0.5))
                        let y0 = Int(fy), y1 = min(y0 + 1, fromH - 1)
                        let ty = Float(fy - Double(y0))
                        for x in 0..<toW {
                            let fx = min(Double(fromW) - 1, max(0, (Double(x) + 0.5) * sx - 0.5))
                            let x0 = Int(fx), x1 = min(x0 + 1, fromW - 1)
                            let tx = Float(fx - Double(x0))
                            let a = src[y0 * fromW + x0], b = src[y0 * fromW + x1]
                            let e = src[y1 * fromW + x0], f = src[y1 * fromW + x1]
                            let top = a + (b - a) * tx, bot = e + (f - e) * tx
                            dst[y * toW + x] = top + (bot - top) * ty
                        }
                    }
                }
            }
        }
        return out
    }
}
