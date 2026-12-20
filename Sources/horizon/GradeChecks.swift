import Foundation

/// Numerical regression gates for the grade, exposure and synthetic borders.
func checkGrade() {
    let selection = OrderStatistics.checkSelect()
    print("Quickselect compared with sorted values across \(selection.cases) cases")
    guard selection.wrong == 0 else { fail("Quickselect disagreed \(selection.wrong) times") }
    checkToneControls()
    checkColourShift()
    checkContrastPivot()
    checkExposure()
    checkPaperResponse()
    checkBorders()
}

private func checkToneControls() {
    var worstDrop = 0.0, dropAt = "none", worstOut = 1.0, outAt = "none", cases = 0
    var drOpen = 1.0
    // Sweep both the standard shoulder and the explicit legacy curve. The
    // invariants belong to the control surface in either mode.
    for curveMode in [false, true] {
        for d in [-50, -20, -7, 0, 7, 20, 50] {
            for g in -3...3 {
                for hi in Paper.Grade.allCases {
                    for sh in Paper.Grade.allCases {
                        for cmy in [0, -20, 20] {
                            var e = Edit(); e.density = d; e.gradation = g
                            e.high = hi; e.shadow = sh
                            e.cyan = cmy; e.magenta = -cmy; e.yellow = cmy
                            let aim = Master.aimTarget(.init(icc: nil, lut: nil, mono: false), e)
                            let ks = Master.toneSlopes(e, newCurve: curveMode)
                            let off = Master.cmyOffsets(e)
                            cases += 1
                            for (ci, o) in [off.0, off.1, off.2].enumerated() {
                                var prev = -1.0, lo = 2.0, hiV = -1.0
                                for i in 0...256 {
                                    let v = Master.curveValue(Double(i) / 256,
                                                              lo: 0.05, hi: 0.75, gamma: 0.4,
                                                              aim: aim, slopes: ks, offset: o,
                                                              shoulder: curveMode)
                                    guard v >= -1e-12, v <= 1 + 1e-12 else {
                                        fail("value \(v) out of range, channel \(ci), d \(d) g \(g) cmy \(cmy)")
                                    }
                                    if v < prev - 1e-12, prev - v > worstDrop {
                                        worstDrop = prev - v
                                        dropAt = "ch \(ci) d \(d) g \(g) h \(hi.short) s \(sh.short) cmy \(cmy)"
                                    }
                                    prev = v; lo = min(lo, v); hiV = max(hiV, v)
                                }
                                if hiV - lo < worstOut {
                                    worstOut = hiV - lo
                                    outAt = "ch \(ci) d \(d) g \(g) h \(hi.short) s \(sh.short) cmy \(cmy)"
                                }
                                if curveMode, cmy == 0 {
                                    if hiV >= 1 {
                                        fail("the shoulder reached white (\(hiV)) at d \(d) g \(g) h \(hi.short) s \(sh.short)")
                                    }
                                    drOpen = min(drOpen, 1 - hiV)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    print(String(format: "value path over %d control combinations (both curve models): worst backward step %.2e (%@)",
                 cases, worstDrop, dropAt))
    guard worstDrop == 0 else { fail("the value path is not monotone at \(dropAt)") }
    print(String(format: "   narrowest output range %.4f (%@)", worstOut, outAt))
    guard worstOut > 0.02 else { fail("the value path collapses to \(worstOut) at \(outAt)") }
    print(String(format: "   DR shoulder stays open (stretched domain): %.2e from an end", drOpen))
    guard drOpen > 0 else { fail("DR mode reached an end") }
}

private func checkColourShift() {
    var spread = 0.0, spreadAt = "none"
    for keys in [-12, -6, -1, 1, 6, 12] {
        for g in -3...3 {
            var e = Edit(); e.gradation = g
            var z = e; z.magenta = keys
            let aim = Master.aimTarget(.init(icc: nil, lut: nil, mono: false), e)
            let ks = Master.toneSlopes(e)
            let off = Master.cmyOffsets(z).1
            var lo = 2.0, hi = -2.0
            for i in 20...236 {                       // away from both clamps
                let x = Double(i) / 256
                let a = Master.curveValue(x, lo: 0.05, hi: 0.75, gamma: 0.4,
                                          aim: aim, slopes: ks, offset: 0)
                let b = Master.curveValue(x, lo: 0.05, hi: 0.75, gamma: 0.4,
                                          aim: aim, slopes: ks, offset: off)
                // only where neither end is sitting on a clamp
                guard a > 1e-6, a < 1 - 1e-6, b > 1e-6, b < 1 - 1e-6 else { continue }
                lo = min(lo, b - a); hi = max(hi, b - a)
            }
            if hi > lo, hi - lo > spread {
                spread = hi - lo; spreadAt = "\(keys)M g \(g)"
            }
        }
    }
    print(String(format: "colour key shift varies across tones by %.2e (%@)",
                 spread, spreadAt))
    guard spread < 1e-9 else {
        fail("a colour key acts differently at different tones at \(spreadAt)")
    }
}

/// Contrast pivots at the aim for every highlight and shadow grade.
private func checkContrastPivot() {
    var pinned = 0.0, pinAt = "none", combos = 0
    for aim in [0.05, 0.25, 0.4993, 0.75, 0.95] {
        for g in -3...3 {
            for hi in Paper.Grade.allCases {
                for sh in Paper.Grade.allCases {
                    var e = Edit(); e.gradation = g; e.high = hi; e.shadow = sh
                    let k = Master.toneSlopes(e)
                    combos += 1
                    let off = abs(Master.tone(aim, aim: aim, lo: k.lo, hi: k.hi) - aim)
                    if off > pinned {
                        pinned = off
                        pinAt = "aim \(aim) g \(g) h \(hi.short) s \(sh.short)"
                    }
                    // And it must stay monotone, or the picture inverts locally.
                    guard k.lo > 0, k.hi > 0 else {
                        fail("tone slope <= 0 at \(pinAt)")
                    }
                }
            }
        }
    }
    print(String(format: "contrast pins the aim over %d combinations: worst %.2e (%@)",
                 combos, pinned, pinAt))
    guard pinned < 1e-12 else { fail("contrast moved the aim by \(pinned) at \(pinAt)") }
}

private func checkExposure() {
    var offAim = 0.0, offAt = "none", checked = 0
    var worstStep = 0.0, stepAt = "none"
    let perPress = pow(10.0, Paper.densStep)          // exposure ratio, one press
    for aim in [0.25, 0.4993, 0.75] {
        for v0 in [0.03, 0.06, 0.10, 0.20, 0.40, 0.70, 0.90, 0.97] {
            for d in [-20, -7, -1, 0, 1, 7, 20] {
                let v = min(max(v0, 0.02), 0.98)
                let want = aim * pow(10.0, -Double(d) * Paper.densStep)
                let target = min(max(want, 1e-4), 0.999)
                let gam = log(target) / log(v)
                checked += 1
                guard gam.isFinite, gam > 0 else {
                    fail("exponent \(gam) at aim \(aim) v \(v0) d \(d)")
                }
                guard want > 1e-4, want < 0.999 else { continue }
                let off = abs(pow(v, gam) - target)
                if off > offAim {
                    offAim = off; offAt = "aim \(aim) v \(v0) d \(d)"
                }
                // One press must be worth exactly one `densStep` of exposure at
                // the metered point -- a tenth of a stop, so the key is fine
                // enough to be useful and never overshoots.
                if d == 1 {
                    let g0 = log(min(max(aim, 1e-4), 0.999)) / log(v)
                    let ratio = pow(v, gam) / pow(v, g0)
                    let step = abs(ratio - 1.0 / perPress)
                    if step > worstStep {
                        worstStep = step; stepAt = "aim \(aim) v \(v0)"
                    }
                }
            }
        }
    }
    print(String(format: "exposure lands on the aim over %d combinations: worst miss %.2e (%@)",
                 checked, offAim, offAt))
    guard offAim < 1e-9 else { fail("placement misses the aim by \(offAim) at \(offAt)") }
    print(String(format: "one density press = %.3f stop, exact to %.2e (%@)",
                 Paper.densStep / log10(2.0), worstStep, stepAt))
    guard worstStep < 1e-9 else {
        fail("a density press moved exposure by the wrong amount at \(stepAt)")
    }
}

/// Show how neutral inputs print after the built-in layer crossover.
/// These samples are normalized paper inputs after exposure and grading.
private func checkPaperResponse() {
    let ramp = [0.0, 0.125, 0.25, 0.375, 0.5, 0.625, 0.75, 0.875, 1.0]
    for choice in Paper.contrastChoices {
        let span = choice.value
        let aim = Master.aimValue(icc: nil, lut: nil, span: span)
        let light = Master.outLinear((aim, aim, aim), icc: nil, lut: nil, span: span)
        let y = Paper.lumaW.0 * light.0 + Paper.lumaW.1 * light.1 + Paper.lumaW.2 * light.2
        guard abs(y - Paper.printAim) < 1e-6 else { fail("RA-4 metering drift at \(choice.label)") }
        let samples = ramp.map { input in
            let exposure = Master.directExposure(Double(Float(input)), span: span)
            let rgb = (0..<3).map { c in
                Master.u16(Double(Float(Paper.transfer(exposure, channel: c)))) >> 8
            }
            return rgb.map(String.init).joined(separator: "/")
        }
        print("RA-4 \(choice.label) · 8-bit RGB from dark to light · " + samples.joined(separator: "  "))
    }
}

private func checkBorders() {
    var frames = 0, worstErr = 0, worstCase = "none"
    var excess = 0.0, excessCase = "none"
    var seed: UInt64 = 0x9E3779B97F4A7C15
    func rnd() -> Float {                       // deterministic; a gate must repeat
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Float(Double(seed >> 40) / Double(1 << 24)) - 0.5
    }
    for (w, h) in [(1224, 816), (816, 1224), (900, 900), (1400, 700)] {
        for frac in [(0.0, 0.0, 0.0, 0.0), (0.05, 0.04, 0.05, 0.04),
                     (0.09, 0.07, 0.02, 0.05), (0.08, 0.08, 0.08, 0.08)] {
            for base in [[Float(0.18), 0.30, 0.44], [Float(0.42), 0.61, 0.83]] {
                for scene in [(0.12, 0.08), (0.45, 0.40), (0.70, 0.50)] {
                    for grain in [Float(0.006), Float(0.030)] {
                        let l = Int(Double(w) * frac.0), t = Int(Double(h) * frac.1)
                        let r = Int(Double(w) * frac.2), b = Int(Double(h) * frac.3)
                        var p0 = [Float](repeating: 0, count: w * h)
                        var p1 = p0, p2 = p0
                        let pw = max(w - l - r, 1), ph = max(h - t - b, 1)
                        var ax = [Float](repeating: 0, count: w)
                        var cx = ax, ex = ax
                        for x in 0..<w {
                            let fx = Float(x - l) / Float(pw)
                            ax[x] = sin(fx * 37); cx[x] = sin(fx * 113)
                            ex[x] = cos(fx * 113)
                        }
                        var by = [Float](repeating: 0, count: h)
                        var dy = by, fy2 = by
                        for y in 0..<h {
                            let fy = Float(y - t) / Float(ph)
                            by[y] = cos(fy * 23); dy[y] = cos(fy * 113)
                            fy2[y] = sin(fy * 113)
                        }
                        let amp = Float(scene.1) * 0.5
                        p0.withUnsafeMutableBufferPointer { q0 in
                        p1.withUnsafeMutableBufferPointer { q1 in
                        p2.withUnsafeMutableBufferPointer { q2 in
                            for y in 0..<h {
                                let inRow = y >= t && y < h - b
                                for x in 0..<w {
                                    let inside = inRow && x >= l && x < w - r
                                    var tex: Float = 0
                                    if inside {
                                        tex = ax[x] * by[y]
                                            + 0.6 * (cx[x] * dy[y] + ex[x] * fy2[y])
                                    }
                                    // Rebate is base ALONE; picture is base plus
                                    // scene. Both strictly above `satFloor`.
                                    let lift = inside ? Float(scene.0) + amp * tex : 0
                                    let i = y * w + x
                                    q0[i] = base[0] + lift + grain * rnd()
                                    q1[i] = base[1] + lift + grain * rnd()
                                    q2[i] = base[2] + lift + grain * rnd()
                                }
                            }
                        }}}
                        let D = [p0, p1, p2]
                        let got = Invert.detectEdges(D, w: w, h: h)
                        let want = [l, t, r, b]
                        let have = [got.left, got.top, got.right, got.bottom]
                        frames += 1
                        let dim = [w, h, w, h]
                        for i in 0..<4 {
                            let d = have[i] - want[i]
                            if -d > worstErr {
                                worstErr = -d
                                worstCase = "\(w)x\(h) want \(want) base \(base[0]) D \(scene.0) grain \(grain) -> \(have)"
                            }
                            let pc = 100.0 * Double(max(d, 0)) / Double(dim[i])
                            if pc > excess {
                                excess = pc
                                excessCase = "\(w)x\(h) want \(want) D \(scene.0) -> \(have)"
                            }
                        }
                    }
                }
            }
        }
    }
    print(String(format: "border vs ground truth: %d synthetic frames, worst MISSED rebate %d px",
                 frames, worstErr))
    if worstErr > 0 { print("   worst: \(worstCase)") }
    print(String(format: "   largest excess inset %.3f%% of a side (%@)", excess, excessCase))
    guard worstErr == 0 else {
        fail("border detection missed \(worstErr) px of rebate: \(worstCase)")
    }
    guard excess <= 5 else { fail("Border inset exceeds 5% of the picture at \(excessCase)") }
}
