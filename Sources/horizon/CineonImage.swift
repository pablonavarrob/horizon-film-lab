import Accelerate
import Foundation
import ImageIO

/// Quantized Cineon codes, shared by the importer and the disk-free workflow.
/// This is the same RGB16 buffer used to encode a cached TIFF.
struct CineonImage: Sendable {
    let rgb: [UInt16]
    let width: Int
    let height: Int

    private var layout: CineonLayout {
        CineonLayout(width: width, height: height, rowBytes: width * 6)
    }

    func preview() -> CineonSamples {
        rgb.withUnsafeBytes { layout.read($0, maxEdge: Master.previewEdge) }
    }

    func master(url: URL, maxEdge: Int? = nil, frame: Invert.Border? = nil,
                crop: Invert.Border? = nil) -> Master {
        rgb.withUnsafeBytes { layout.master($0, url: url, maxEdge: maxEdge, frame: frame, crop: crop) }
    }
}

/// A preview can be decimated during inversion. Its measurements must wait
/// until all frames have contributed to the roll's gate and carrier mask.
struct CineonSamples: Sendable {
    let planes: [[UInt16]]
    let width: Int
    let height: Int
    let factor: Int

    func mask(_ frame: Invert.Border?) -> Invert.Border? {
        guard let frame, !frame.isEmpty else { return nil }
        return Invert.Border(left: frame.left / factor, top: frame.top / factor,
                             right: frame.right / factor, bottom: frame.bottom / factor)
    }

    func measured(url: URL, frame: Invert.Border?) -> Master {
        let scaled = mask(frame)
        let ends = Master.measureEnds(planes, width: width, height: height, mask: scaled)
        return Master(url: url, width: width, height: height, planes: planes,
                      frameMask: scaled, ends: ends)
    }
}

extension Master {
    static let previewEdge = 1400

    /// Read code values directly. Drawing into a colour-managed context would
    /// transform the density samples before inversion and grading.
    static func load(_ url: URL, maxEdge: Int? = nil,
                     frame: Invert.Border? = nil, crop: Invert.Border? = nil) throws -> Master {
        if url.lastPathComponent.hasSuffix(".ntg.tif"), let mapped = MappedRGB16TIFF(url) {
            let layout = CineonLayout(width: mapped.width, height: mapped.height,
                                      rowBytes: mapped.width * 6, bigEndian: true)
            return mapped.pixels.withUnsafeBytes {
                layout.master($0, url: url, maxEdge: maxEdge, frame: frame, crop: crop)
            }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw Err("Cannot read \(url.lastPathComponent)")
        }
        guard image.bitsPerComponent == 16, image.colorSpace?.model == .rgb,
              !image.bitmapInfo.contains(.floatComponents) else {
            throw Err("\(url.lastPathComponent) must be a 16-bit RGB Cineon master")
        }
        let w = image.width, h = image.height, components = image.bitsPerPixel / 16
        guard w > 0, h > 0, (3...4).contains(components),
              image.bytesPerRow >= w * components * 2, image.bytesPerRow % 2 == 0,
              let data = image.dataProvider?.data as Data?,
              data.count / image.bytesPerRow >= h else {
            throw Err("Invalid pixel buffer in \(url.lastPathComponent)")
        }
        let leading = [.first, .premultipliedFirst, .noneSkipFirst].contains(image.alphaInfo)
        let layout = CineonLayout(width: w, height: h, rowBytes: image.bytesPerRow,
                                  components: components, first: leading && components == 4 ? 1 : 0,
                                  bigEndian: image.byteOrderInfo == .order16Big)
        return data.withUnsafeBytes {
            layout.master($0, url: url, maxEdge: maxEdge, frame: frame, crop: crop)
        }
    }
}

/// Both Cineon previews and direct ICC proofs use integer box means. For
/// a narrow panorama the entire short edge may fit into a single sample.
struct BoxReduction {
    let factor: Int
    let width: Int
    let height: Int
    let blockWidth: Int
    let blockHeight: Int

    init(width w: Int, height h: Int, maxEdge: Int?) {
        factor = maxEdge.map { 1 + (max(w, h) - 1) / max($0, 1) } ?? 1
        width = max(1, w / factor)
        height = max(1, h / factor)
        blockWidth = min(w, factor)
        blockHeight = min(h, factor)
    }
}

/// Shared geometry for interleaved RGB buffers in RAM and ImageIO pixel data.
private struct CineonLayout {
    let width: Int
    let height: Int
    let rowBytes: Int
    var components = 3
    var first = 0
    var bigEndian = false

    func master(_ raw: UnsafeRawBufferPointer, url: URL, maxEdge: Int?,
                frame: Invert.Border?, crop: Invert.Border?) -> Master {
        // Grade on the same uncropped preview grid at every output size.
        let samples = read(raw, maxEdge: Master.previewEdge)
        let preview = samples.measured(url: url, frame: frame)
        let cropped = crop?.isEmpty == false
        let target = BoxReduction(width: width, height: height, maxEdge: maxEdge)
        if !cropped, samples.factor == target.factor { return preview }
        let output = read(raw, maxEdge: maxEdge, crop: crop)
        return Master(url: url, width: output.width, height: output.height, planes: output.planes,
                      frameMask: cropped ? nil : output.mask(frame), ends: preview.ends)
    }

    func read(_ raw: UnsafeRawBufferPointer, maxEdge: Int?, crop: Invert.Border? = nil) -> CineonSamples {
        let box = (crop ?? .init()).inner(w: width, h: height, least: 17)
        let cw = box.x1 - box.x0, ch = box.y1 - box.y0
        let target = BoxReduction(width: cw, height: ch, maxEdge: maxEdge)
        let f = target.factor, w = target.width, h = target.height
        var red = [UInt16](repeating: 0, count: w * h)
        var green = [UInt16](repeating: 0, count: w * h)
        var blue = [UInt16](repeating: 0, count: w * h)
        // Synchronous bands read immutable input and own disjoint rows of
        // each destination. All pointers expire when these closures return.
        nonisolated(unsafe) let start = raw.baseAddress! + box.y0 * rowBytes + (box.x0 * components + first) * 2
        // Keep all three pointers within their respective mutation scopes.
        red.withUnsafeMutableBufferPointer { r in
        green.withUnsafeMutableBufferPointer { g in
        blue.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let rp = r.baseAddress!, gp = g.baseAddress!, bp = b.baseAddress!
            if f == 1, components == 3, !bigEndian {
                func buffer(_ data: UnsafeMutableRawPointer, stride: Int) -> vImage_Buffer {
                    vImage_Buffer(data: data, height: vImagePixelCount(h),
                                  width: vImagePixelCount(w), rowBytes: stride)
                }
                var source = buffer(UnsafeMutableRawPointer(mutating: start), stride: rowBytes)
                var rd = buffer(rp, stride: w * 2), gd = buffer(gp, stride: w * 2)
                var bd = buffer(bp, stride: w * 2)
                if vImageConvert_RGB16UtoPlanar16U(&source, &rd, &gd, &bd, 0) == kvImageNoError {
                    return
                }
            }

            // Integer box means preserve the same rounding at every resolution.
            // A request for a tiny thumbnail can cover more than 65536 samples.
            let area = UInt64(target.blockWidth * target.blockHeight)
            let bands = min(h, max(1, ProcessInfo.processInfo.activeProcessorCount))
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                for y in (h * band / bands)..<(h * (band + 1) / bands) {
                    for x in 0..<w {
                        var sr: UInt64 = 0, sg: UInt64 = 0, sb: UInt64 = 0
                        for dy in 0..<target.blockHeight {
                            let row = (start + (y * f + dy) * rowBytes).assumingMemoryBound(to: UInt16.self)
                            var i = x * f * components
                            for _ in 0..<target.blockWidth {
                                sr += UInt64(bigEndian ? row[i].byteSwapped : row[i])
                                sg += UInt64(bigEndian ? row[i + 1].byteSwapped : row[i + 1])
                                sb += UInt64(bigEndian ? row[i + 2].byteSwapped : row[i + 2])
                                i += components
                            }
                        }
                        let i = y * w + x
                        rp[i] = UInt16(sr / area)
                        gp[i] = UInt16(sg / area)
                        bp[i] = UInt16(sb / area)
                    }
                }
            }
        }}}
        return CineonSamples(planes: [red, green, blue], width: w, height: h, factor: f)
    }
}
