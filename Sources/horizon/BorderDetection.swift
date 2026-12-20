import Foundation

extension Invert {

    /// The frame rectangle inside the gate, in pixels.
    struct Border: Codable, Equatable {
        var left = 0, top = 0, right = 0, bottom = 0   // insets
        var isEmpty: Bool { left == 0 && top == 0 && right == 0 && bottom == 0 }

        /// The inside of the border as half-open bounds, or the whole image if
        /// what is left would be too small to measure. Callers reading pixel
        /// statistics all want this: the rebate renders near-black and the gate
        /// near-white, and either one in the numbers dominates them.
        func inner(w: Int, h: Int, least: Int = 32) -> (x0: Int, x1: Int, y0: Int, y1: Int) {
            guard left >= 0, right >= 0, top >= 0, bottom >= 0,
                  left <= w, right <= w - left, top <= h, bottom <= h - top,
                  w - left - right >= least, h - top - bottom >= least else {
                return (0, w, 0, h)
            }
            return (left, w - right, top, h - bottom)
        }

        /// Use the most conservative inset on each side so a missed edge
        /// on one frame does not skew its exposure estimate.
        static func gate(of borders: [String: Border]) -> Border {
            borders.values.reduce(into: Border()) {
                $0.left = max($0.left, $1.left)
                $0.top = max($0.top, $1.top)
                $0.right = max($0.right, $1.right)
                $0.bottom = max($0.bottom, $1.bottom)
            }
        }

    }

    /// Border detected at full res, applied to half-res data.
    static func halveBorder(_ b: Border) -> Border {
        Border(left: b.left / 2, top: b.top / 2, right: b.right / 2, bottom: b.bottom / 2)
    }

    // Horizontal and vertical rebates have different texture thresholds.
    static let edgeFlatCol: Float = 0.030
    static let edgeFlatRow: Float = 0.045
    /// Nothing may crop more than this per side, ever. The truth on a real roll
    /// is at most 6.1% of the width; the old detector once took 22%. A frame is
    /// a rectangle near the middle of the capture, so a runaway edge is always
    /// wrong and this bounds the damage to something survivable no matter how
    /// badly the search is fooled.
    static let edgeCap = 0.12
    /// Where the carrier reads. A clip, so it survives base subtraction.
    static let gateCeiling = (maxCodeD * 0.985)
    static let edgeRun = 24

    static let satFloor: Float = 0.02

    /// Cineon ceiling in density, for spotting the opaque carrier.
    static let maxCodeD = (Paper.maxCode - Paper.codeOffset) / Paper.codeSlope

    /// Sample the outer bands. Spread is the interquartile range of mean
    /// density, with separate channel medians for the film-base test.
    private static func lineStats(_ D: [[Float]], w: Int, h: Int, vertical: Bool,
                                  skip: (Int, Int) = (0, 0))
        -> (spread: [Float], med3: [[Float]]) {
        let n = vertical ? w : h                 // lines to profile
        let m = vertical ? h : w                 // extent along each line
        let lo = skip.0, hi = m - skip.1
        guard hi - lo > 32 else {
            return ([Float](repeating: 0, count: n),
                    [[Float]](repeating: [Float](repeating: 0, count: n), count: 3))
        }
        let stride = max(1, (hi - lo) / 420)      // ~420 samples is plenty
        var spread = [Float](repeating: 0, count: n)
        // Use per-channel medians. The per-channel MAX beats the mean of
        // three by 41% on worst-case margin -- a deep shadow keeps its exposure
        // in one dye layer and a mean averages that away.
        var med3 = [[Float]](repeating: [Float](repeating: 0, count: n), count: 3)
        var ch = [[Float]](repeating: [], count: 3)
        var buf = [Float](); buf.reserveCapacity((hi - lo) / stride + 1)
        // rebateRun only visits the two outer bands. The central lines
        // cannot affect the border or its pooled channel medians.
        let cap = Int(Double(n) * edgeCap)
        guard cap > edgeRun else { return (spread, med3) }
        for i in 0..<n where i < cap || i >= n - cap {
            buf.removeAll(keepingCapacity: true)
            for c in 0..<3 { ch[c].removeAll(keepingCapacity: true) }
            var total = 0, j = lo
            while j < hi {
                let idx = vertical ? j * w + i : i * w + j
                let r = D[0][idx], g = D[1][idx], b = D[2][idx]
                total += 1
                // Saturated samples are dropped rather than averaged in: one
                // clipped channel drags the mean toward zero and takes the IQR
                // with it, which is how a blown border band came to look flatter
                // than film.
                if min(r, min(g, b)) > satFloor {
                    buf.append((r + g + b) / 3)
                    ch[0].append(r); ch[1].append(g); ch[2].append(b)
                }
                j += stride
            }
            // A line that is mostly destroyed cannot be classified. It must fail
            // LOUDLY: leaving spread at its initial 0 makes it read as perfectly
            // flat, i.e. as border, which is the opposite of what not-knowing
            // should mean. This hole predates the saturation test -- the old
            // `buf.count > 8` bail-out did exactly that.
            guard buf.count > 8, buf.count * 2 > total else {
                spread[i] = .greatestFiniteMagnitude
                continue
            }
            let q = buf.count / 4
            let low = OrderStatistics.select(&buf, q)
            spread[i] = OrderStatistics.select(&buf, buf.count - 1 - q) - low
            for c in 0..<3 {
                med3[c][i] = OrderStatistics.select(&ch[c], buf.count / 2)
            }
        }
        return (spread, med3)
    }

    /// Count a contiguous low-texture band near film base or an opaque
    /// carrier edge. A sustained stretch of image detail ends the band.
    private static func rebateRun(_ spread: [Float], _ med3: [[Float]],
                                  flat flatFloor: Float, base: [Float]?, tol: Float,
                                  sliver allowSliver: Bool, reversed: Bool) -> Int {
        let n = spread.count
        let cap = min(n - 1, Int(Double(n) * edgeCap))
        guard cap > edgeRun else { return 0 }
        // Derive the noise floor from this axis's own quietest lines,
        // not a self-calibrating gap test. This can be loosened to 1.8x the 1st
        // percentile ONLY because the density test below now rejects flat
        // picture -- on its own it costs roll B its heights. Swept: k = 1.6/1.8/
        // 2.2 gives roll A 9.8/9.2/9.6 and roll B 43.7/43.1/60.0.
        var usable = [Float]()
        usable.reserveCapacity(cap)
        for i in 0..<cap {
            let v = spread[reversed ? n - 1 - i : i]
            if v.isFinite { usable.append(v) }
        }
        var flat = flatFloor
        if usable.count > 16 {
            usable.sort()
            flat = max(flatFloor, usable[max(0, usable.count / 100)] * 1.8)
        }
        let sliver = Int(Double(n) * 0.025)     // 160 px on a 6464 px axis
        var streak = 0, edge = 0
        for i in 0..<cap {
            let k = reversed ? n - 1 - i : i
            let q = spread[k]
            let opaque = min(med3[0][k], min(med3[1][k], med3[2][k])) >= Float(gateCeiling)
            var atBase = true
            if let bs = base {
                var worst: Float = 0
                for c in 0..<3 { worst = max(worst, med3[c][k] - bs[c]) }
                atBase = worst < tol
            }
            let isBorder = opaque || (q < flat && atBase)
            if isBorder { streak = 0; edge = i + 1; continue }
            streak += 1
            guard streak >= edgeRun else { continue }
            let start = i - streak + 1
            if allowSliver && start <= sliver && streak <= sliver { streak = 0; continue }
            return edge
        }
        return 0
    }

    /// Estimate a provisional film base from the low-density mode of the
    /// outer 12% of each axis. Reject pixels with saturated channels.
    static func provisionalBase(_ D: [[Float]], w: Int, h: Int) -> [Float]? {
        let bx = max(1, Int(Double(w) * 0.12)), by = max(1, Int(Double(h) * 0.12))
        let bins = 3000, top: Float = 6.0
        var hist = [[Int]](repeating: [Int](repeating: 0, count: bins), count: 3)
        var count = 0
        var y = 0
        while y < h {
            let inTopBot = y < by || y >= h - by
            var x = 0
            while x < w {
                if inTopBot || x < bx || x >= w - bx {
                    let i = y * w + x
                    let r = D[0][i], g = D[1][i], b = D[2][i]
                    if min(r, min(g, b)) > satFloor {
                        for c in 0..<3 {
                            let v = min(max(D[c][i], 0), top)
                            hist[c][min(bins - 1, Int(v / top * Float(bins)))] += 1
                        }
                        count += 1
                    }
                }
                x += 4
            }
            y += 4
        }
        guard count > 500 else { return nil }
        var out = [Float](repeating: 0, count: 3)
        for c in 0..<3 {
            // The lowest quarter of the mass: the base is the thin end, and the
            // picture above it would otherwise dominate the mode.
            var acc = 0, cut = bins - 1
            for b in 0..<bins { acc += hist[c][b]; if acc >= count / 4 { cut = b; break } }
            var best = 0, bestAt = 0
            for b in 0...cut {
                var sum = 0
                for k in max(0, b - 12)...min(bins - 1, b + 12) { sum += hist[c][k] }
                if sum > best { best = sum; bestAt = b }
            }
            out[c] = (Float(bestAt) + 0.5) / Float(bins) * top
        }
        return out
    }

    /// Measure columns first, then exclude those insets from row sampling.
    static func detectEdges(_ D: [[Float]], w: Int, h: Int) -> Border {
        let capW = Int(Double(w) * edgeCap), capH = Int(Double(h) * edgeCap)
        // Estimate each channel’s base from the outer ring, before any
        // border is known. nil means the frame gave no unsaturated ring mass, in
        // which case the density test abstains and flatness decides alone.
        let prov = provisionalBase(D, w: w, h: h)
        // Columns first, over the full height.
        let col = lineStats(D, w: w, h: h, vertical: true)
        let left = min(rebateRun(col.spread, col.med3, flat: edgeFlatCol,
                                 base: prov, tol: 0.15,
                                 sliver: true, reversed: false), capW)
        let right = min(rebateRun(col.spread, col.med3, flat: edgeFlatCol,
                                  base: prov, tol: 0.15,
                                  sliver: true, reversed: true), capW)
        var measured: [Float]? = nil
        var pool = [[Float]](repeating: [], count: 3)
        for c in 0..<3 {
            if left > 32 {
                pool[c] += (0..<left).map { col.med3[c][$0] }
                    .filter { $0 < Float(gateCeiling) }
            }
            if right > 32 {
                pool[c] += ((w - right)..<w).map { col.med3[c][$0] }
                    .filter { $0 < Float(gateCeiling) }
            }
        }
        // Gate filtering is per channel: green or blue can be empty even when
        // red has enough samples. Keep the provisional base unless all three
        // channels have enough data for a measured base.
        if pool.allSatisfy({ $0.count > 16 }) {
            measured = (0..<3).map { c -> Float in
                pool[c].sort(); return pool[c][pool[c].count / 2]
            }
        }
        let row = lineStats(D, w: w, h: h, vertical: false, skip: (left, right))
        let b = Border(left: left,
                       top: min(rebateRun(row.spread, row.med3,
                                          flat: edgeFlatRow, base: measured ?? prov,
                                          tol: measured == nil ? 0.15 : 0.06,
                                          sliver: false, reversed: false), capH),
                       right: right,
                       bottom: min(rebateRun(row.spread, row.med3,
                                             flat: edgeFlatRow, base: measured ?? prov,
                                             tol: measured == nil ? 0.15 : 0.06,
                                             sliver: false, reversed: true), capH))

        return b
    }

}
