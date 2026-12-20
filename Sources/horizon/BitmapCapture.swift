import Accelerate
import Foundation
import ImageIO

/// The source samples as supplied by ImageIO, before colour management.
/// Keep the layout rules common to calibration and later renders.
struct BitmapCapture: Sendable {
    let w: Int
    let h: Int
    private let data: Data
    private let bits: Int
    private let gray: Bool
    private let components: Int
    private let rowBytes: Int
    private let offset: Int
    private let swap: Bool
    private let reversed: Bool

    init(_ url: URL) throws {
        if let mapped = MappedRGB16TIFF(url) { self.init(mapped) }
        else { try self.init(decoding: url) }
    }

    private init(_ file: MappedRGB16TIFF) {
        w = file.width
        h = file.height
        data = file.pixels
        bits = 16
        gray = false
        components = 3
        rowBytes = file.width * 6
        offset = 0
        swap = true
        reversed = false
    }

    /// General ImageIO path, also used as the reference in parity checks.
    init(decoding url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let data = image.dataProvider?.data as Data? else {
            throw Err("Cannot read \(url.lastPathComponent)")
        }
        let w = image.width, h = image.height
        bits = image.bitsPerComponent
        guard (bits == 16 || bits == 8), !image.bitmapInfo.contains(.floatComponents) else {
            throw Err("\(url.lastPathComponent) needs 8-bit or 16-bit integer samples")
        }
        gray = image.colorSpace?.model == .monochrome
        components = image.bitsPerPixel / bits
        rowBytes = image.bytesPerRow
        guard gray || image.colorSpace?.model == .rgb,
              (gray ? 1...2 : 3...4).contains(components),
              w > 0, h > 0, w <= Int(Int32.max) / h,
              rowBytes >= w * components * (bits / 8),
              rowBytes.isMultiple(of: bits / 8), data.count / rowBytes >= h else {
            throw Err("Expected grayscale or RGB pixel data in \(url.lastPathComponent)")
        }
        if bits == 8 {
            FileHandle.standardError.write(Data("! \(url.lastPathComponent) is 8-bit. Density precision will be coarse.\n".utf8))
        }
        let leading = [.first, .premultipliedFirst, .noneSkipFirst].contains(image.alphaInfo)
        offset = leading && components.isMultiple(of: 2) ? 1 : 0
        swap = image.byteOrderInfo == .order16Big
        reversed = bits == 8 && components == 4 && image.byteOrderInfo == .order32Little
        self.data = data
        self.w = w
        self.h = h
    }

    private func slot(_ channel: Int) -> Int {
        let index = (gray ? 0 : channel) + offset
        return reversed ? components - 1 - index : index
    }

    func planes(channel: Int?) -> [[Float]] {
        let channels = gray ? [0] : channel.map { [$0] } ?? [0, 1, 2]
        return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            channels.map { c in
                let slot = slot(c)
                return [Float](unsafeUninitializedCapacity: w * h) { dst, count in
                    // Synchronous bands write disjoint rows of this plane.
                    nonisolated(unsafe) let start = buf.baseAddress!, target = dst.baseAddress!
                    let bands = min(h, 8)
                    DispatchQueue.concurrentPerform(iterations: bands) { band in
                        let first = h * band / bands, last = h * (band + 1) / bands
                        for y in first..<last {
                            let row = start + y * rowBytes
                            let result = target + y * w
                            if bits == 8 {
                                let src = row.assumingMemoryBound(to: UInt8.self) + slot
                                vDSP_vfltu8(src, components, result, 1, vDSP_Length(w))
                            } else {
                                let src = row.assumingMemoryBound(to: UInt16.self) + slot
                                if swap {
                                    for x in 0..<w { result[x] = Float(src[x * components].byteSwapped) }
                                } else {
                                    vDSP_vfltu16(src, components, result, 1, vDSP_Length(w))
                                }
                            }
                        }
                        var scale: Float = bits == 8 ? 1 / 255 : 1 / 65535
                        let block = target + first * w
                        vDSP_vsmul(block, 1, &scale, block, 1, vDSP_Length((last - first) * w))
                    }
                    count = w * h
                }
            }
        }
    }

    /// Once the base is known, each uncorrected integer sample maps to
    /// exactly one Cineon code. Evaluate the normal inversion on a ramp
    /// and apply the result directly, avoiding full-size float planes.
    func inverted(mono: Bool, base: [Double]) -> CineonImage {
        let levels = 1 << bits
        let scale = 1 / Float(levels - 1)
        let ramp = (0..<levels).map { Float($0) * scale }
        var planes = [ramp, ramp, ramp]
        Invert.densityInPlace(&planes, dark: nil, response: nil)
        let codes = Invert.encode(&planes, w: levels, h: 1, base: base).rgb
        let red = slot(0), green = slot(mono ? 0 : 1), blue = slot(mono ? 0 : 2)
        let n = w * h
        // All workers read the same source and fill disjoint output rows.
        let pixels = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            nonisolated(unsafe) let start = bytes.baseAddress!
            return [UInt16](unsafeUninitializedCapacity: 3 * n) { buffer, initialized in
                nonisolated(unsafe) let dst = buffer.baseAddress!
                let bands = min(h, 8)
                DispatchQueue.concurrentPerform(iterations: bands) { band in
                    for y in (h * band / bands)..<(h * (band + 1) / bands) {
                        let row = start + rowBytes * y
                        let target = dst + 3 * y * w
                        func index(_ i: Int) -> Int {
                            if bits == 8 { return Int(row.assumingMemoryBound(to: UInt8.self)[i]) * 3 }
                            let value = row.assumingMemoryBound(to: UInt16.self)[i]
                            return Int(swap ? value.byteSwapped : value) * 3
                        }
                        for x in 0..<w {
                            let i = x * components
                            target[3 * x] = codes[index(i + red)]
                            target[3 * x + 1] = codes[index(i + green) + 1]
                            target[3 * x + 2] = codes[index(i + blue) + 2]
                        }
                    }
                }
                initialized = 3 * n
            }
        }
        return CineonImage(rgb: pixels, width: w, height: h)
    }
}
