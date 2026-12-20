import Foundation

/// A red-fastest 3D print LUT. Each channel can have a distinct input domain.
struct PrintLUT: Sendable {
    let size: Int
    let data: [Float]
    let name: String
    let domainMin: SIMD3<Float>
    let domainMax: SIMD3<Float>
    private let scale: SIMD3<Float>

    static func load(_ url: URL) throws -> PrintLUT {
        let text = try String(contentsOf: url, encoding: .utf8)
        let name = url.lastPathComponent
        var grid = 0
        var low = SIMD3<Float>.zero, high = SIMD3<Float>(repeating: 1)
        var values: [Float] = []
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.drop(while: { $0 == "\u{feff}" }).prefix { $0 != "#" }
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let key = fields.first?.uppercased() else { continue }
            let invalid = Err("\(name) has an invalid entry on line \(index + 1)")
            func number(_ field: Substring) throws -> Float {
                guard let v = Float(field), v.isFinite else { throw invalid }
                return v
            }
            switch key {
            case "TITLE": continue
            case "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE":
                throw Err("\(name) includes a 1D LUT. Choose a 3D print LUT.")
            case "LUT_3D_SIZE":
                guard grid == 0, fields.count == 2, let n = Int(fields[1]), n > 1,
                      n <= (Int.max / 3) / n / n else { throw invalid }
                grid = n
            case "LUT_3D_INPUT_RANGE":
                guard fields.count == 3 else { throw invalid }
                low = SIMD3(repeating: try number(fields[1]))
                high = SIMD3(repeating: try number(fields[2]))
            case "DOMAIN_MIN", "DOMAIN_MAX":
                guard fields.count == 4 else { throw invalid }
                let domain = try SIMD3(number(fields[1]), number(fields[2]), number(fields[3]))
                if key == "DOMAIN_MIN" { low = domain } else { high = domain }
            default:
                guard fields.count == 3 else { throw invalid }
                for field in fields { values.append(try number(field)) }
            }
        }
        guard grid > 1 else { throw Err("\(name) is missing LUT_3D_SIZE") }
        guard values.count == grid * grid * grid * 3 else {
            throw Err("\(name) needs \(grid * grid * grid) entries. Found \(values.count / 3).")
        }
        let scale = SIMD3<Float>(repeating: Float(grid - 1)) / (high - low)
        guard (0..<3).allSatisfy({ scale[$0].isFinite && scale[$0] > 0 }) else {
            throw Err("\(name) has an invalid channel input range")
        }
        return PrintLUT(size: grid, data: values, name: url.deletingPathExtension().lastPathComponent,
                        domainMin: low, domainMax: high, scale: scale)
    }

    // MARK: - Apply

    /// Trilinear interpolation. One sample, three normalised log inputs.
    @inline(__always)
    func sample(_ rIn: Float, _ gIn: Float, _ bIn: Float) -> (Float, Float, Float) {
        let n = size - 1
        func axis(_ value: Float, _ c: Int) -> (Int, Int, Float) {
            let t = min(max((value - domainMin[c]) * scale[c], 0), Float(n))
            let i = min(Int(t), n - 1)
            return (i, i + 1, t - Float(i))
        }
        let (r0, r1, fr) = axis(rIn, 0)
        let (g0, g1, fg) = axis(gIn, 1)
        let (b0, b1, fb) = axis(bIn, 2)
        // .cube order: red fastest, then green, then blue.
        @inline(__always) func at(_ ri: Int, _ gi: Int, _ bi: Int) -> (Float, Float, Float) {
            let o = ((bi * size + gi) * size + ri) * 3
            return (data[o], data[o + 1], data[o + 2])
        }
        @inline(__always) func mix(_ a: (Float, Float, Float), _ b: (Float, Float, Float),
                                   _ t: Float) -> (Float, Float, Float) {
            (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
        }
        let c00 = mix(at(r0, g0, b0), at(r1, g0, b0), fr)
        let c10 = mix(at(r0, g1, b0), at(r1, g1, b0), fr)
        let c01 = mix(at(r0, g0, b1), at(r1, g0, b1), fr)
        let c11 = mix(at(r0, g1, b1), at(r1, g1, b1), fr)
        return mix(mix(c00, c10, fg), mix(c01, c11, fg), fb)
    }

    /// Horizon expects print LUTs authored for gamma 2.4 display output.
    /// Convert that signal to sRGB for the screen and exported files.
    @inline(__always)
    static func toSRGB(_ v: Float) -> Float {
        let lin = powf(min(max(v, 0), 1), 2.4)
        return Float(Paper.srgbEncode(Double(lin)))
    }

    /// The built-in stocks. Checks the app bundle first, then the source tree
    /// beside the executable -- running the raw SPM binary has no bundle
    /// resources, which is the same trap the logo fell into.
    static func bundled() -> [URL] {
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("luts")) }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
        dirs.append(exe.appendingPathComponent("luts"))
        // .build/release/horizon -> ../../Resources/luts
        dirs.append(exe.deletingLastPathComponent().deletingLastPathComponent()
                       .appendingPathComponent("Resources/luts"))
        dirs.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                       .appendingPathComponent("Resources/luts"))
        for d in dirs {
            guard let f = try? FileManager.default.contentsOfDirectory(
                at: d, includingPropertiesForKeys: nil) else { continue }
            let cubes = f.filter { $0.pathExtension.lowercased() == "cube" }
            if !cubes.isEmpty { return cubes.sorted { $0.lastPathComponent < $1.lastPathComponent } }
        }
        return []
    }
}
