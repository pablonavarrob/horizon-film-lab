import Foundation

enum OrderStatistics {
    /// Partition in place. All entries before k are at most a[k], so the
    /// preceding order statistic is the maximum of that prefix.
    static func select<T: BinaryFloatingPoint>(_ a: inout [T], _ k: Int) -> T {
        guard !a.isEmpty else { return 0 }
        var lo = 0, hi = a.count - 1
        let k = min(max(k, 0), a.count - 1)
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            // Median-of-three, so already-sorted input is not the worst case.
            if a[mid] < a[lo] { a.swapAt(mid, lo) }
            if a[hi] < a[lo] { a.swapAt(hi, lo) }
            if a[hi] < a[mid] { a.swapAt(hi, mid) }
            let pivot = a[mid]
            var i = lo, j = hi
            while i <= j {
                while a[i] < pivot { i += 1 }
                while a[j] > pivot { j -= 1 }
                if i <= j { a.swapAt(i, j); i += 1; j -= 1 }
            }
            if k <= j { hi = j } else if k >= i { lo = i } else { return a[k] }
        }
        return a[lo]
    }

    /// `select` is a hand-written partition, so prove it against `sorted()`.
    /// Returns the number of disagreements, which must be zero.
    static func checkSelect() -> (cases: Int, wrong: Int) {
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> Double {                        // xorshift, so it is repeatable
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed % 100_000) / 1000.0
        }
        var cases = 0, wrong = 0
        // Sizes around the even/odd boundary, plus the degenerate ones, plus
        // all-equal input which is where a naive partition loops forever.
        for n in [1, 2, 3, 4, 5, 17, 64, 65, 999, 1000, 4097] {
            for mode in 0..<3 {
                var a = (0..<n).map { i -> Double in
                    switch mode {
                    case 0: return rnd()
                    case 1: return 7.0                // all equal
                    default: return Double(n - i)     // reverse sorted
                    }
                }
                let want = a.sorted()
                for k in [0, n / 2, Int(0.5 * Double(n - 1)), n - 1] {
                    var copy = a
                    cases += 1
                    if select(&copy, k) != want[min(max(k, 0), n - 1)] { wrong += 1 }
                }
                a = []
            }
        }
        return (cases, wrong)
    }

    /// Exact selection for large nonnegative density arrays. IEEE Float
    /// bit patterns have the same ordering as their values above zero.
    /// Count upper words first, then only the lower words in the winning
    /// bin. This avoids moving millions of pixels or rounding their values.
    private static func densityRanks(_ samples: [Float], upper: Int) -> (low: Double, high: Double)? {
        let bins = 1 << 16
        var head = [Int](repeating: 0, count: bins)
        for sample in samples {
            guard sample.sign == .plus, sample.isFinite else { return nil }
            head[Int(sample.bitPattern >> 16)] += 1
        }

        var rank = upper, bin = 0
        while rank >= head[bin] {
            rank -= head[bin]
            bin += 1
        }
        let prefix = UInt32(bin) << 16
        var previous: UInt32 = 0
        var tail = [Int](repeating: 0, count: bins)
        for sample in samples {
            let bits = sample.bitPattern
            if bits >> 16 == bin {
                tail[Int(bits & 0xffff)] += 1
            } else if bits < prefix {
                previous = max(previous, bits)
            }
        }
        for i in tail.indices where tail[i] > 0 {
            let bits = prefix | UInt32(i)
            if rank < tail[i] {
                let high = Double(Float(bitPattern: bits))
                return (rank == 0 ? Double(Float(bitPattern: previous)) : high, high)
            }
            previous = bits
            rank -= tail[i]
        }
        return nil
    }

    /// Linear interpolation between neighbouring order statistics, including
    /// the midpoint of the two central samples for an even-sized median.
    static func percentile(_ samples: inout [Float], _ percent: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let position = min(max(percent, 0), 100) / 100 * Double(samples.count - 1)
        let upper = Int(ceil(position))
        let low: Double, high: Double
        if samples.count >= 131_072, let ranks = densityRanks(samples, upper: upper) {
            (low, high) = ranks
        } else {
            high = Double(select(&samples, upper))
            guard position < Double(upper) else { return high }
            low = Double(samples[..<upper].max()!)
        }
        let fraction = position - Double(upper - 1)
        return low * (1 - fraction) + high * fraction
    }
}
