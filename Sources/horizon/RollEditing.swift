import Foundation

/// All grade changes pass through RollStore.mutate for undo and persistence.
extension RollStore {
    func select(_ i: Int) { if frames.indices.contains(i) { selected = i } }
    func step(_ d: Int) { select(min(max(selected + d, 0), frames.count - 1)) }

    // MARK: Key actions, in the machine's units and signs
    func bump(cyan: Int = 0, magenta: Int = 0, yellow: Int = 0, density: Int = 0) {
        mutate {
            $0.cyan = ($0.cyan + cyan).clamped(Paper.cmyRange)
            $0.magenta = ($0.magenta + magenta).clamped(Paper.cmyRange)
            $0.yellow = ($0.yellow + yellow).clamped(Paper.cmyRange)
            $0.density = ($0.density + density).clamped(Paper.densRange)
        }
    }
    func rotate(_ turns: Int = 1) {
        mutate { $0.quarterTurns = ($0.quarterTurns + turns) % 4 }
    }
    /// Rotate the whole roll — scans off the same carrier share an orientation.
    func rotateAll(_ turns: Int = 1) {
        mutate(Array(frames.indices)) { $0.quarterTurns = ($0.quarterTurns + turns) % 4 }
    }
    func resetColour() {
        mutate { $0.clearColour() }
    }
    func resetPrinterLights() {
        mutate {
            $0.clearColour()
            $0.density = 0
        }
    }
    func resetTone() {
        mutate {
            $0.high = .standard
            $0.shadow = .standard
            $0.gradation = 0
        }
    }
    func resetDensity() { mutate { $0.density = 0 } }
    func setHigh(_ g: Paper.Grade) { mutate { $0.high = g } }
    func setShadow(_ g: Paper.Grade) { mutate { $0.shadow = g } }
    func setGradation(_ g: Int) {
        mutate { $0.gradation = min(max(g, Paper.gradationRange.0),
                                    Paper.gradationRange.1) }
    }

    func copyEdit() {
        guard let f = current else { return }
        clipboard = f.edit
        status = "copied C\(f.edit.cyan) M\(f.edit.magenta) Y\(f.edit.yellow) D\(f.edit.density)"
    }
    func pasteEdit() {
        guard let c = clipboard else { return }
        applyCorrections(c)
        status = "pasted onto frame \(selected + 1)"
    }
    func pasteAll() {
        guard let c = clipboard else { return }
        applyCorrections(c, to: Array(frames.indices))
        status = "pasted onto all \(frames.count) frames"
    }
    /// Apply printer settings to following frames, preserving their orientation.
    func hold() {
        guard let current, selected + 1 < frames.count else { return }
        let following = Array((selected + 1)..<frames.count)
        applyCorrections(current.edit, to: following)
        status = "Applied corrections to \(following.count) following frames"
    }

    private func applyCorrections(_ corrections: Edit, to indices: [Int]? = nil) {
        mutate(indices) { edit in
            let orientation = edit.quarterTurns
            edit = corrections
            edit.quarterTurns = orientation
        }
    }
}

/// Persisted corrections and orientation for one frame.
struct Edit: Codable, Equatable {
    var cyan = 0, magenta = 0, yellow = 0
    var density = 0                          // key presses, +-50
    var high: Paper.Grade = .standard      // Tone Adjustment, highlight side
    var shadow: Paper.Grade = .standard    // Tone Adjustment, shadow side
    var gradation: Int = 0
    var quarterTurns = 0        // F2 Rotate, 0-3 clockwise
    /// Separate automatic offsets make repeated roll correction idempotent
    /// while preserving the operator's integer printer-light adjustments.
    var autoCyan = 0.0, autoMagenta = 0.0, autoYellow = 0.0

    var hasPrinterChanges: Bool {
        cyan != 0 || magenta != 0 || yellow != 0 || density != 0 ||
            autoCyan != 0 || autoMagenta != 0 || autoYellow != 0
    }
    var hasToneChanges: Bool { high != .standard || shadow != .standard || gradation != 0 }
    var isNeutral: Bool { !hasPrinterChanges && !hasToneChanges && quarterTurns == 0 }

    mutating func clearColour() {
        cyan = 0
        magenta = 0
        yellow = 0
        autoCyan = 0
        autoMagenta = 0
        autoYellow = 0
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cyan = try c.decodeIfPresent(Int.self, forKey: .cyan) ?? 0
        magenta = try c.decodeIfPresent(Int.self, forKey: .magenta) ?? 0
        yellow = try c.decodeIfPresent(Int.self, forKey: .yellow) ?? 0
        density = try c.decodeIfPresent(Int.self, forKey: .density) ?? 0
        high = ((try? c.decodeIfPresent(Int.self, forKey: .high)) ?? nil)
            .flatMap(Paper.Grade.init(rawValue:)) ?? .standard
        shadow = ((try? c.decodeIfPresent(Int.self, forKey: .shadow)) ?? nil)
            .flatMap(Paper.Grade.init(rawValue:)) ?? .standard
        gradation = try c.decodeIfPresent(Int.self, forKey: .gradation) ?? 0
        quarterTurns = try c.decodeIfPresent(Int.self, forKey: .quarterTurns) ?? 0
        autoCyan = (try? c.decodeIfPresent(Double.self, forKey: .autoCyan)) ?? 0
        autoMagenta = (try? c.decodeIfPresent(Double.self, forKey: .autoMagenta)) ?? 0
        autoYellow = (try? c.decodeIfPresent(Double.self, forKey: .autoYellow)) ?? 0
        cyan = cyan.clamped(Paper.cmyRange); magenta = magenta.clamped(Paper.cmyRange)
        yellow = yellow.clamped(Paper.cmyRange); density = density.clamped(Paper.densRange)
        gradation = min(max(gradation, -3), 3)
        quarterTurns = ((quarterTurns % 4) + 4) % 4
        autoCyan = autoCyan.isFinite ? min(max(autoCyan, -30), 30) : 0
        autoMagenta = autoMagenta.isFinite ? min(max(autoMagenta, -30), 30) : 0
        autoYellow = autoYellow.isFinite ? min(max(autoYellow, -30), 30) : 0
    }
    init() {}
    /// The reference machine shows an unset key as "No"; 0 reads better here.
    static func keyLabel(_ v: Int) -> String { v == 0 ? "0" : (v > 0 ? "+\(v)" : "\(v)") }

    mutating func apply(_ b: Paper.ToneButton) {
        high = b.effect.high
        shadow = b.effect.shadow
    }

    /// Share signed values across filmstrip captions, tooltips and VoiceOver.
    func summary(compact: Bool = false) -> String {
        var parts = [String]()
        for (key, value) in [("C", cyan), ("M", magenta), ("Y", yellow), ("D", density)] where value != 0 {
            parts.append(key + Self.keyLabel(value))
        }
        if autoCyan != 0 || autoMagenta != 0 || autoYellow != 0 { parts.append("Auto") }
        if compact {
            if high != .standard || shadow != .standard { parts.append("Tone") }
        } else {
            if high != .standard { parts.append("H \(high.short)") }
            if shadow != .standard { parts.append("S \(shadow.short)") }
        }
        if gradation != 0 { parts.append("G" + Self.keyLabel(gradation)) }
        if quarterTurns != 0 { parts.append("\(quarterTurns * 90)°") }
        return parts.joined(separator: " ")
    }
}

extension Int {
    func clamped(_ r: Int) -> Int { Swift.min(Swift.max(self, -r), r) }
}
