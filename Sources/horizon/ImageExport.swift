import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension Master {
    func render(_ edit: Edit, _ term: Terminator) -> RenderedImage {
        RenderedImage(rgb: render16(edit, term), width: width, height: height)
            .rotated(by: edit.quarterTurns)
    }

    func cgImage(_ edit: Edit, bits: Int, _ term: Terminator = .current) throws -> CGImage {
        try render(edit, term).cgImage(bits: bits)
    }

    func write(_ edit: Edit, to url: URL, as type: UTType, quality: Double = 0.92,
               _ term: Terminator = .current, metadata: [String: Any] = [:]) throws {
        try render(edit, term).write(to: url, as: type, quality: quality, metadata: metadata)
    }
}

/// An oriented sRGB frame. Both export formats use the same pixels and crop.
struct RenderedImage {
    let rgb: [UInt16]
    let width: Int
    let height: Int

    func rotated(by turns: Int) -> RenderedImage {
        let q = ((turns % 4) + 4) % 4
        guard q != 0 else { return self }
        let (w, h) = q == 2 ? (width, height) : (height, width)
        // Traverse small tiles so a quarter turn does not stride through the
        // entire destination for each row. Tiles write disjoint rectangles.
        let tile = 32
        let output = [UInt16](unsafeUninitializedCapacity: rgb.count) { buffer, initialized in
            nonisolated(unsafe) let dst = buffer.baseAddress!
            let stripes = (height + tile - 1) / tile
            DispatchQueue.concurrentPerform(iterations: stripes) { stripe in
                let y0 = stripe * tile
                for x0 in stride(from: 0, to: width, by: tile) {
                    for y in y0..<min(y0 + tile, height) {
                        for x in x0..<min(x0 + tile, width) {
                            let from = (y * width + x) * 3
                            let to: Int
                            switch q {
                            case 1: to = (x * w + height - 1 - y) * 3
                            case 2: to = rgb.count - from - 3
                            default: to = ((width - 1 - x) * w + y) * 3
                            }
                            dst[to] = rgb[from]
                            dst[to + 1] = rgb[from + 1]
                            dst[to + 2] = rgb[from + 2]
                        }
                    }
                }
            }
            initialized = rgb.count
        }
        return RenderedImage(rgb: output, width: w, height: h)
    }

    func cgImage(bits: Int) throws -> CGImage {
        guard bits == 8 || bits == 16 else { throw Err("Choose 8 or 16 bits per component") }
        let bytes: Data
        if bits == 16 {
            bytes = rgb.withUnsafeBufferPointer { Data(buffer: $0) }
        } else {
            var data = Data(count: rgb.count)
            data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                nonisolated(unsafe) let dst = raw.bindMemory(to: UInt8.self).baseAddress!
                Master.bands(rgb.count) { lo, hi in
                    for i in lo..<hi { dst[i] = UInt8(rgb[i] >> 8) }
                }
            }
            bytes = data
        }
        let order: CGBitmapInfo = bits == 16 ? .byteOrder16Little : []
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: bits,
                                  bitsPerPixel: bits * 3, bytesPerRow: width * 3 * bits / 8,
                                  space: space, bitmapInfo: order, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw Err("Cannot build a \(bits)-bit image") }
        return image
    }

    func write(to url: URL, as type: UTType, quality: Double = 0.92,
               metadata: [String: Any] = [:]) throws {
        let image = try cgImage(bits: type == .jpeg ? 8 : 16)
        try ImageExport.write(image, to: url, as: type, quality: quality, metadata: metadata)
    }
}

enum ImageExport {
    static func write(_ image: CGImage, to url: URL, as type: UTType, quality: Double = 0.92,
                      metadata: [String: Any] = [:]) throws {
        let exists = Err("\(url.lastPathComponent) already exists. Choose a different name or folder.")
        guard !FileManager.default.fileExists(atPath: url.path) else { throw exists }
        // Encode the final file once in its destination directory. Only publish
        // it when ImageIO finishes, even if another export started concurrently.
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".horizon-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let dest = CGImageDestinationCreateWithURL(temporary as CFURL,
                                                         type.identifier as CFString, 1, nil)
        else { throw Err("Cannot create \(url.lastPathComponent)") }
        var properties = metadata
        if type == .jpeg { properties[kCGImageDestinationLossyCompressionQuality as String] = quality }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw Err("Cannot write \(url.lastPathComponent)")
        }
        if renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) != 0 {
            let code = errno
            if code == EEXIST { throw exists }
            if code == ENOTSUP || code == EINVAL {
                // Some network volumes do not provide exclusive rename.
                try FileManager.default.moveItem(at: temporary, to: url)
            } else {
                throw Err("Cannot save \(url.lastPathComponent). \(String(cString: strerror(code)))")
            }
        }
    }
}
