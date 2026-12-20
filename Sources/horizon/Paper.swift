import Foundation

/// Horizon’s RA-4 approximation. The original curve is attributed to
/// AF3-212E §16. Crossover, white compression and control steps are
/// creative choices and can be evaluated separately from that curve.
enum Paper {

    /// Relative log exposure and corresponding Status A density.
    static let logE: [Double] = [-0.9, -0.8, -0.7, -0.6, -0.5, -0.4, -0.3, -0.2, -0.1,
                                 0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9]
    static let density: [Double] = [0.060, 0.064, 0.078, 0.102, 0.178, 0.224, 0.360,
                                    0.526, 0.771, 1.083, 1.395, 1.688, 1.948, 2.148,
                                    2.298, 2.376, 2.452, 2.452, 2.458]

    static let dMin = 0.060
    static let dMax: (Double, Double, Double) = (2.66, 2.53, 2.48)   // R > G > B
    /// Concentrate differences between the channel peaks in the shoulder.
    static let shoulderN = 3.0

    /// Curve position near the 0.80 density anchor used for the aim print.
    /// The frame meter sets exposure without moving this pivot.
    static let midGreyLogE = -0.091

    /// A layer contrast adjustment around mid-grey gives warm highlights
    /// and cooler shadows. The two sides use independent strengths.
    nonisolated(unsafe) static var crossoverHigh = 0.150   // highlight side
    nonisolated(unsafe) static var crossoverShadow = 0.060 // shadow side
    static func channelTilt(_ channel: Int, highlight: Bool) -> Double {
        if highlight { return [1.00, 0.00, -1.00][channel] }
        return [1.00, -0.80, -0.20][channel]
    }

    /// Cineon density conversion and printer-light steps.
    static let codeOffset = 95.0, codeSlope = 500.0, maxCode = 1023.0

    static let cmyStep = 0.02118930  // log10(1.05), 5% of exposure
    static let densStep = 0.03010300 // log10(2)/10, one tenth of a stop
    static let cmyRange = 30, densRange = 50

    enum Grade: Int, CaseIterable, Codable, Identifiable {
        case soft2 = -2, soft = -1, standard = 0, hard = 1, hard2 = 2
        var id: Int { rawValue }
        var short: String {
            switch self {
            case .soft2: return "SOFT+"; case .soft: return "SOFT"
            case .standard: return "STD"
            case .hard: return "HARD"; case .hard2: return "HARD+"
            }
        }
        var title: String {
            switch self {
            case .soft2: return "Soft +"; case .soft: return "Soft"
            case .standard: return "Std"
            case .hard: return "Hard"; case .hard2: return "Hard +"
            }
        }
    }

    /// Soften negative steps because the highlight shoulder limits how
    /// much a positive step can move an already bright pixel.
    static let softDamp = 0.6

    static let gradationStep = 0.12

    /// Legacy rolls retain their saved grade when the control range changes.
    nonisolated(unsafe) static var newCurve = true
    static var gradationRange: (Int, Int) { newCurve ? (-3, 3) : (-3, 2) }

    /// Menu choices, saved preferences and command-line proofs use the
    /// same values. The built-in paper and external models have distinct
    /// controls because the paper already has a highlight shoulder.
    typealias CurveChoice = (label: String, value: Double)
    static let contrastChoices: [CurveChoice] = [("Calmer", 1.2), ("Normal", 1.4), ("Punchier", 1.6)]
    static let rolloffChoices: [CurveChoice] = [("Softer", 0.20), ("Normal", 0.30), ("Harder", 0.45)]

    /// The external-model shoulder rolls off highlights before the LUT or ICC.
    /// A low knee of 1 keeps the entire shadow range linear.
    nonisolated(unsafe) static var kneeHigh = 0.3
    nonisolated(unsafe) static var kneeLow = 1.0

    /// Built-in paper contrast spans 1.2, 1.4 or 1.6 log exposure units.
    nonisolated(unsafe) static var directSpan = 1.4

    static func gradeAmount(_ g: Grade) -> Double {
        let v = Double(g.rawValue)
        return v < 0 ? v * softDamp : v
    }

    /// Paired presets for the command-line renderer.
    enum ToneButton: String, CaseIterable, Identifiable {
        case standard, allSoft, allHard, shadowSoft, shadowHard, highlightSoft, highlightHard
        var id: String { rawValue }

        var label: String {
            switch self {
            case .standard: return "Standard"
            case .allSoft: return "All Soft"
            case .allHard: return "All Hard"
            case .shadowSoft: return "Shadow Soft"
            case .shadowHard: return "Shadow Hard"
            case .highlightSoft: return "Highlight Soft"
            case .highlightHard: return "Highlight Hard"
            }
        }
        var effect: (high: Grade, shadow: Grade) {
            switch self {
            case .standard:      return (.standard, .standard)
            case .allSoft:       return (.soft, .soft)
            case .allHard:       return (.hard, .hard)
            case .highlightSoft: return (.soft, .standard)
            case .highlightHard: return (.hard, .standard)
            case .shadowSoft:    return (.standard, .soft)
            case .shadowHard:    return (.standard, .hard)
            }
        }
    }

    private static func interpDensity(_ e: Double) -> Double {
        if e <= logE[0] { return density[0] }
        if e >= logE[logE.count - 1] { return density[density.count - 1] }
        var lo = 0, hi = logE.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if logE[mid] <= e { lo = mid } else { hi = mid }
        }
        let t = (e - logE[lo]) / (logE[hi] - logE[lo])
        return density[lo] + t * (density[hi] - density[lo])
    }

    /// Convert paper density to reflectance relative to Dmin, then sRGB.
    @inline(__always)
    static func transfer(_ e: Double, channel c: Int,
                         crossoverHigh: Double = Paper.crossoverHigh,
                         crossoverShadow: Double = Paper.crossoverShadow) -> Double {
        srgbEncode(pow(10.0, dMin - paperDensity(e, channel: c,
                                               crossoverHigh: crossoverHigh, crossoverShadow: crossoverShadow)))
    }

    static func paperDensity(_ eWarped: Double, channel: Int,
                             crossoverHigh: Double = Paper.crossoverHigh,
                             crossoverShadow: Double = Paper.crossoverShadow) -> Double {
        // Apply crossover after tone adjustments so its pivot tracks the paper.
        let d = eWarped - midGreyLogE
        let hiSide = d < 0
        let e = midGreyLogE + d * (1 + (hiSide ? crossoverHigh : crossoverShadow)
                                       * channelTilt(channel, highlight: hiSide))
        let last = density[density.count - 1]
        var shape = (interpDensity(e) - dMin) / (last - dMin)
        shape = min(max(shape, 0), 1)
        let shared = dMin + shape * (last - dMin)
        let peak = channel == 0 ? dMax.0 : (channel == 1 ? dMax.1 : dMax.2)
        let dens = shared + pow(shape, shoulderN) * (peak - last)
        // Softplus preserves a highlight slope near the paper-white limit.
        let floor = dMin + whiteFloor
        let t = (dens - floor) / whiteSoftness
        return floor + whiteSoftness * (t > 20 ? t : log(1 + exp(t)))
    }

    /// Paper white approaches the 8-bit equivalent of 248.
    static let whiteSoftness = 0.015
    static let whiteFloor: Double = -log10(srgbDecode(248.0 / 255.0))

    @inline(__always)
    static func srgbDecode(_ v: Double) -> Double {
        let x = min(max(v, 0), 1)
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    static func srgbEncode(_ v: Float) -> Float {
        let x = min(max(v, 0), 1)
        return x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055
    }

    static func srgbEncode(_ v: Double) -> Double {
        let x = min(max(v, 0), 1)
        return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1.0 / 2.4) - 0.055
    }

    /// The meter targets 18% linear luminance using the active print model.
    static let printAim = 0.18

    static let lumaW = (0.2126, 0.7152, 0.0722)

    /// The UI and CLI configure defaults here. Background work captures
    /// a Master.Terminator once per operation.
    nonisolated(unsafe) static var monochrome = false

    nonisolated(unsafe) static var printLUT: PrintLUT?
    nonisolated(unsafe) static var outputICC: ICCOnly.Transform?

    static var modelName: String {
        outputICC?.name ?? printLUT?.name ?? "Horizon RA-4 (built-in)"
    }
}
