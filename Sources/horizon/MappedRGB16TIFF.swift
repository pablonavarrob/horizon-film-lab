import Foundation

/// The exact contiguous RGB16 layout written by macOS ImageIO. This can
/// be both an original capture and a cached master. Other TIFF layouts use
/// the normal decoder, including compressed, tiled or colour-indexed files.
struct MappedRGB16TIFF {
    let width: Int
    let height: Int
    let pixels: Data

    init?(_ url: URL) {
        guard ["tif", "tiff"].contains(url.pathExtension.lowercased()),
              let file = try? url.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey, .fileSizeKey]),
              file.isRegularFile == true, file.volumeIsLocal == true,
              let size = file.fileSize, size <= UInt32.max,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let dimensions = data.withUnsafeBytes(Self.dimensions) else { return nil }
        width = dimensions.width
        height = dimensions.height
        // Data slices retain their backing storage. Access this slice via
        // withUnsafeBytes, whose buffer starts at the first pixel.
        pixels = data[8..<(8 + width * height * 6)]
    }

    private enum Tag: Int, CaseIterable {
        case width = 256, height = 257, bits = 258, compression = 259
        case photometric = 262, fillOrder = 266, stripOffsets = 273, orientation = 274
        case samples = 277, rowsPerStrip = 278, stripSizes = 279, planar = 284
        case resolutionUnit = 296, sampleFormat = 339, profile = 34675
    }

    /// Big-endian baseline TIFF with pixel data between the 8-byte header
    /// and the first image directory. Inspect the tags and every strip
    /// before handing a contiguous buffer to the Cineon reader.
    private static func dimensions(_ bytes: UnsafeRawBufferPointer) -> (width: Int, height: Int)? {
        func short(_ index: Int) -> Int {
            Int(bytes.loadUnaligned(fromByteOffset: index, as: UInt16.self).bigEndian)
        }
        func long(_ index: Int) -> Int {
            Int(bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self).bigEndian)
        }
        guard bytes.count >= 14, long(0) == 0x4D4D002A else { return nil }
        let directory = long(4)
        guard directory >= 8, directory <= bytes.count - 6 else { return nil }
        let count = short(directory)
        guard count == Tag.allCases.count, directory + 6 + count * 12 <= bytes.count,
              long(directory + 2 + count * 12) == 0 else { return nil }
        var entries: [Tag: Int] = [:]
        for (i, tag) in Tag.allCases.enumerated() {
            let offset = directory + 2 + 12 * i
            guard short(offset) == tag.rawValue else { return nil }
            entries[tag] = offset
        }

        func value(_ tag: Tag) -> Int {
            guard let p = entries[tag], short(p + 2) == 3, long(p + 4) == 1 else { return -1 }
            return short(p + 8)
        }
        func triple(_ tag: Tag, equals expected: Int) -> Bool {
            guard let p = entries[tag], short(p + 2) == 3, long(p + 4) == 3 else { return false }
            let offset = long(p + 8)
            guard offset <= bytes.count - 6 else { return false }
            return (0..<3).allSatisfy { short(offset + 2 * $0) == expected }
        }
        let w = value(.width), h = value(.height), rows = value(.rowsPerStrip)
        guard w > 0, h > 0, rows > 0, directory == 8 + w * h * 6,
              triple(.bits, equals: 16), value(.compression) == 1, value(.photometric) == 2,
              value(.fillOrder) == 1,
              value(.orientation) == 1, value(.samples) == 3,
              value(.planar) == 1, triple(.sampleFormat, equals: 1) else { return nil }
        let strips = (h + rows - 1) / rows
        func stripTable(_ tag: Tag) -> Int? {
            guard let p = entries[tag], short(p + 2) == 4, long(p + 4) == strips else { return nil }
            let base = strips == 1 ? p + 8 : long(p + 8)
            return base + strips * 4 <= bytes.count ? base : nil
        }
        guard let offsets = stripTable(.stripOffsets), let sizes = stripTable(.stripSizes) else { return nil }
        for i in 0..<strips {
            let y = i * rows
            guard long(offsets + 4 * i) == 8 + y * w * 6,
                  long(sizes + 4 * i) == min(rows, h - y) * w * 6 else { return nil }
        }
        return (w, h)
    }
}
