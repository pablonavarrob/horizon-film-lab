import Accelerate
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension Invert {
    /// Subtract film base, apply the Cineon slope and round to RGB16.
    /// Process small contiguous blocks to keep intermediate floating-point
    /// values in cache and avoid a full-size scratch plane per worker.
    static func encode(_ density: inout [[Float]], w: Int, h: Int, base: [Double]) -> CineonImage {
        let n = w * h, planes = density
        let rgb = [UInt16](unsafeUninitializedCapacity: n * 3) { output, initialized in
            nonisolated(unsafe) let pixels = output.baseAddress!
            Master.bands(n) { first, last in
                let chunk = min(16384, last - first)
                var work = [Float](repeating: 0, count: chunk)
                var slope = Float(Paper.codeSlope), offset = Float(Paper.codeOffset)
                var zero: Float = 0, ceiling = Float(Paper.maxCode)
                var scale = Float(65535.0 / Paper.maxCode), half: Float = 0.5
                work.withUnsafeMutableBufferPointer { buffer in
                    let tmp = buffer.baseAddress!
                    for i in stride(from: first, to: last, by: chunk) {
                        let count = vDSP_Length(min(last - i, chunk))
                        for c in 0..<3 {
                            var subtract = -Float(base[c])
                            planes[c].withUnsafeBufferPointer { src in
                                vDSP_vsadd(src.baseAddress! + i, 1, &subtract, tmp, 1, count)
                            }
                            // Codes below reference black are valid. Clamp only
                            // after adding the reference black offset.
                            vDSP_vsmsa(tmp, 1, &slope, &offset, tmp, 1, count)
                            vDSP_vclip(tmp, 1, &zero, &ceiling, tmp, 1, count)
                            vDSP_vsmsa(tmp, 1, &scale, &half, tmp, 1, count)
                            vDSP_vfixu16(tmp, 1, pixels + 3 * i + c, 3, count)
                        }
                    }
                }
            }
            initialized = n * 3
        }
        density.removeAll()
        return CineonImage(rgb: rgb, width: w, height: h)
    }

    static func writeMaster(_ rgb: [UInt16], w: Int, h: Int, to url: URL) throws {
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).writing.tif")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!   // tag only; data is density
        let bytes = rgb.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 16,
                                bitsPerPixel: 48, bytesPerRow: w * 6, space: cs,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
                                    .union(.byteOrder16Little),
                                provider: provider, decode: nil,
                                shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(temporary as CFURL,
                            UTType.tiff.identifier as CFString, 1, nil)
        else { throw Err("cannot write \(url.lastPathComponent)") }
        // Keep masters uncompressed for fast reopening and direct sampling.
        CGImageDestinationAddImage(dest, img, [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]
        ] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw Err("cannot finalise \(url.lastPathComponent)")
        }
        // POSIX rename replaces an existing master in one filesystem operation.
        // A crash never leaves a half-written file with the committed name.
        guard rename(temporary.path, url.path) == 0 else {
            throw Err("cannot commit \(url.lastPathComponent): \(String(cString: strerror(errno)))")
        }
    }
}
