import CoreImage
import Foundation

/// Both file paths end at the same normalized, linear RGB planes consumed by
/// Invert. Camera RAW is decoded in memory; no intermediate image is written.
enum CaptureDecoder {
    static let bitmapExtensions: Set<String> = ["tif", "tiff", "png"]
    static let rawExtensions: Set<String> = [
        "3fr", "arw", "cr2", "cr3", "dng", "erf", "iiq", "mos", "nef",
        "nrw", "orf", "pef", "raf", "raw", "rwl", "rw2", "srw"
    ]
    static let supportedExtensions = bitmapExtensions.union(rawExtensions)

    static func isRAW(_ url: URL) -> Bool {
        rawExtensions.contains(url.pathExtension.lowercased())
    }

    static func isSupported(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    static func files(in folder: URL) throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
        return files.filter {
            isSupported($0) && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
        }
    }

    /// Apple's RAW pipeline must still demosaic, map camera channels to RGB, and
    /// use its camera white point. All optional photographic enhancement is zero.
    /// The output colour space is linear; no print or display curve is applied.
    private static func rawFilter(_ url: URL) throws -> CIRAWFilter {
        guard let filter = CIRAWFilter(imageURL: url) else {
            throw Err("Apple RAW decoder cannot open \(url.lastPathComponent)")
        }
        // Keep sensor pixel orientation, as ImageIO does for TIFF sample data.
        filter.orientation = .up
        filter.isDraftModeEnabled = false
        filter.scaleFactor = 1
        filter.exposure = 0
        filter.baselineExposure = 0
        filter.shadowBias = 0
        filter.boostAmount = 0
        filter.boostShadowAmount = 1
        filter.isGamutMappingEnabled = false
        filter.isLensCorrectionEnabled = false
        filter.luminanceNoiseReductionAmount = 0
        filter.colorNoiseReductionAmount = 0
        filter.sharpnessAmount = 0
        filter.contrastAmount = 0
        filter.detailAmount = 0
        filter.moireReductionAmount = 0
        filter.localToneMapAmount = 0
        filter.extendedDynamicRangeAmount = 0
        filter.linearSpaceFilter = nil
        // Disable highlight recovery on systems that expose the option.
        let recoverySetter = NSSelectorFromString("setHighlightRecoveryEnabled:")
        if filter.responds(to: recoverySetter) {
            filter.setValue(false, forKey: "highlightRecoveryEnabled")
        }
        return filter
    }

    static func imageSize(_ url: URL) -> (w: Int, h: Int)? {
        guard let filter = try? rawFilter(url),
              let w = Int(exactly: filter.nativeSize.width), let h = Int(exactly: filter.nativeSize.height),
              w > 0, h > 0, w <= Int(Int32.max) / h else { return nil }
        return (w, h)
    }

    // Share Core Image's compiled kernels across captures. Each demosaic
    // still uses its own mutable CIRAWFilter.
    private static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
    private static let context = linear.map {
        CIContext(options: [.workingColorSpace: $0, .outputColorSpace: $0, .cacheIntermediates: false])
    }

    static func planes(_ url: URL, channel: Int? = nil) throws -> (p: [[Float]], w: Int, h: Int) {
        let filter = try rawFilter(url)
        guard let output = filter.outputImage else {
            throw Err("Apple RAW decoder could not demosaic \(url.lastPathComponent)")
        }
        let bounds = output.extent.integral
        guard let w = Int(exactly: bounds.width), let h = Int(exactly: bounds.height),
              w > 0, h > 0, w <= Int(Int32.max) / h else {
            throw Err("Invalid RAW dimensions for \(url.lastPathComponent)")
        }
        guard let linear else { throw Err("Linear RGB colour space unavailable") }
        guard let context else { throw Err("Core Image cannot start the RAW renderer for \(url.lastPathComponent).") }
        var rgba = [Float](repeating: 0, count: w * h * 4)
        // The void bitmap render API can leave the buffer untouched when
        // Core Image cannot start. Wait for a throwing task before reading
        // the samples, and reject an entirely unwritten alpha channel.
        do {
            try rgba.withUnsafeMutableBytes { bytes in
                let destination = CIRenderDestination(bitmapData: bytes.baseAddress!, width: w,
                    height: h, bytesPerRow: w * 16, format: .RGBAf)
                destination.colorSpace = linear
                destination.isClamped = false
                destination.isDithered = false
                let task = try context.startTask(toRender: output, from: bounds,
                                                 to: destination, at: .zero)
                _ = try task.waitUntilCompleted()
            }
        } catch {
            throw Err("Cannot decode \(url.lastPathComponent). \(error.localizedDescription)")
        }
        guard stride(from: 3, to: rgba.count, by: 4).contains(where: { rgba[$0] > 0 }) else {
            throw Err("Core Image returned no pixels for \(url.lastPathComponent). Check the RAW decoder.")
        }
        let channels = channel.map { [$0] } ?? [0, 1, 2]
        let rgb = channels.map { c in
            [Float](unsafeUninitializedCapacity: w * h) { dst, count in
                for i in 0..<(w * h) {
                    let value = rgba[i * 4 + c]
                    dst[i] = value.isFinite ? max(0, value) : 0
                }
                count = w * h
            }
        }
        return (rgb, w, h)
    }
}
