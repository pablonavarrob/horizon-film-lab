import Foundation

extension Invert {
    struct FrameSize: Codable, Hashable, Sendable {
        let width: Int
        let height: Int
    }

    struct Session: Codable {
        var layout: String = "rgb3"
        var inversionID: UUID?
        var pendingLayout: String?
        var pendingCacheMasters: Bool?
        /// An empty selection requests local flat-field detection on rebuild.
        var pendingFlatFields: [String]?
        var sourceRecipe: SourceRecipe?
        var cacheMasters: Bool { sourceRecipe == nil }
        var hasPendingChanges: Bool {
            pendingCarrierMaskEnabled != nil || pendingLayout != nil
                || pendingCacheMasters != nil || pendingFlatFields != nil
        }
        var lcc: [String] = []
        /// Per-frame frame rectangle, keyed by master stem. The film's position
        /// shifts between captures, so one rectangle per roll is not enough --
        /// and this is a MASK for statistics, never a crop.
        var frameBorders: [String: Border] = [:]
        var frameSizes: [String: FrameSize] = [:]
        /// Beta: supplemental statistics geometry for uncertain frames. Pixels
        /// remain untouched; film-base estimation retains the ordinary border.
        var carrierBorders: [String: Border] = [:]
        var carrierMaskEnabled = false
        /// A requested change awaiting full re-inversion. The applied flag
        /// continues to describe the current saved cache until that completes.
        var pendingCarrierMaskEnabled: Bool? = nil
        var perFrameBase = true
        var useBorder = true
        /// Film type changes the render and survives re-inversion.
        var monochrome = false

        init(layout: String = "rgb3", lcc: [String] = [],
             frameBorders: [String: Border] = [:],
             carrierBorders: [String: Border] = [:], carrierMaskEnabled: Bool = false,
             pendingCarrierMaskEnabled: Bool? = nil,
             perFrameBase: Bool = true,
             useBorder: Bool = true, monochrome: Bool = false) {
            self.layout = layout; self.lcc = lcc
            self.frameBorders = frameBorders; self.perFrameBase = perFrameBase
            self.carrierBorders = carrierBorders
            self.carrierMaskEnabled = carrierMaskEnabled
            self.pendingCarrierMaskEnabled = pendingCarrierMaskEnabled
            self.useBorder = useBorder; self.monochrome = monochrome
        }

        /// Missing keys use the historical defaults so older rolls keep
        /// their measurements as fields are added to the session.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            layout = try c.decodeIfPresent(String.self, forKey: .layout) ?? "rgb3"
            inversionID = try c.decodeIfPresent(UUID.self, forKey: .inversionID)
            pendingLayout = try c.decodeIfPresent(String.self, forKey: .pendingLayout)
            pendingCacheMasters = try c.decodeIfPresent(Bool.self, forKey: .pendingCacheMasters)
            pendingFlatFields = try c.decodeIfPresent([String].self, forKey: .pendingFlatFields)
            sourceRecipe = try c.decodeIfPresent(SourceRecipe.self, forKey: .sourceRecipe)
            lcc = try c.decodeIfPresent([String].self, forKey: .lcc) ?? []
            frameBorders = try c.decodeIfPresent([String: Border].self,
                                                 forKey: .frameBorders) ?? [:]
            frameSizes = try c.decodeIfPresent([String: FrameSize].self, forKey: .frameSizes) ?? [:]
            carrierBorders = try c.decodeIfPresent([String: Border].self,
                                                   forKey: .carrierBorders) ?? [:]
            carrierMaskEnabled = try c.decodeIfPresent(Bool.self,
                                                       forKey: .carrierMaskEnabled) ?? false
            pendingCarrierMaskEnabled = try c.decodeIfPresent(Bool.self,
                                                              forKey: .pendingCarrierMaskEnabled)
            perFrameBase = try c.decodeIfPresent(Bool.self, forKey: .perFrameBase) ?? true
            useBorder = try c.decodeIfPresent(Bool.self, forKey: .useBorder) ?? true
            monochrome = try c.decodeIfPresent(Bool.self, forKey: .monochrome) ?? false
        }
    }

    /// session.json sits one level above the cache the masters go into. One
    /// definition, because the writer and both readers disagreeing would be
    /// invisible until a roll silently lost its rectangles.
    static func sessionURL(beside out: URL) -> URL {
        out.deletingLastPathComponent().appendingPathComponent("session.json")
    }

    static func loadSession(beside out: URL) -> Session? {
        guard let d = try? Data(contentsOf: sessionURL(beside: out)) else { return nil }
        return try? JSONDecoder().decode(Session.self, from: d)
    }
}

/// Meter through the common gate plus any carrier evidence for this frame.
/// The optional crop always uses just the individual detected border.
struct RollGeometry {
    let frames: [String: Invert.Border]
    private let sizes: [String: Invert.FrameSize]
    private let gates: [Invert.FrameSize: Invert.Border]
    private let legacyGate: Invert.Border
    private let carrier: [String: Invert.Border]

    init(_ session: Invert.Session? = nil) {
        frames = session?.frameBorders ?? [:]
        sizes = session?.frameSizes ?? [:]
        carrier = session?.carrierMaskEnabled == true ? session?.carrierBorders ?? [:] : [:]
        legacyGate = .gate(of: frames)
        // Insets are pixel counts. Only compare matching dimensions, or
        // retain the original roll-wide rule for sessions without sizes.
        var groups: [Invert.FrameSize: [String: Invert.Border]] = [:]
        if sizes.count == frames.count {
            for (name, border) in frames {
                if let size = sizes[name] { groups[size, default: [:]][name] = border }
            }
        }
        gates = groups.mapValues { .gate(of: $0) }
    }

    func statisticsGate(for name: String) -> Invert.Border {
        let gate = sizes[name].flatMap { gates[$0] } ?? legacyGate
        guard let extra = carrier[name] else { return gate }
        return .init(left: max(gate.left, extra.left), top: max(gate.top, extra.top),
                     right: max(gate.right, extra.right), bottom: max(gate.bottom, extra.bottom))
    }
}
