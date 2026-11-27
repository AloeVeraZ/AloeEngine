// The eye, native: ego.js's eye (aloeveraz.github.io, High FX) and the parts of portfolio.js
// round it, in Swift and Metal, with no web page under it.
//
// - Glyphs: portfolioGlyphs, the characters ranked by how much of their cell they ink.
// - EyeModel: ego.js's update() and everything that drives it (asleep, rouse, the build, the
//   swirl into the iris, waking, looking about, blinking, following, lull), and the page's
//   wallpaper rules (shut again after a while without a click).
// - Effects: portfolio.js's switch canvas as the eye uses it: the ripple from a press and the
//   swirl into the iris, worked out on a small grid of character cells.
// - EyeView: an NSView on a CAMetalLayer that draws it all at the frame rate asked for, and
//   stops asking for frames at all when paused, so the last frame simply stays on the screen.

import Cocoa
import Metal
import simd
import QuartzCore
import CoreText

private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }
private func smooth(_ lo: Double, _ hi: Double, _ v: Double) -> Double {
    let t = clamp((v - lo) / (hi - lo), 0, 1)
    return t * t * (3 - 2 * t)
}
private func rnd() -> Double { Double.random(in: 0..<1) }
/// The wall clock the eye runs on, which a recording sets itself (RecordSleep.swift) so its
/// frames come out at the right moments however fast they are made.
enum EyeClock { static var override: Double? }
private func nowMs() -> Double { EyeClock.override ?? CACurrentMediaTime() * 1000 }

// MARK: - Glyphs

/// White on clear, each character in a cell `height` pixels tall, from the emptiest to the
/// fullest, ranked by how much of the cell it inks, a few kept at even steps (portfolioGlyphs).
final class Glyphs {
    static let candidates = Array(" .`',:;-~^_!i|l/\\()[]{}?+=<>1tfjrxnuvczXYUJCLQ0OZmwqpdbkhao*#MW&8%B@$")
    static let steps = 24
    let width: Int, height: Int, count: Int
    let texture: MTLTexture

    private static var made: [String: Glyphs] = [:]
    static func make(_ device: MTLDevice, height h: Double, wide: Double = 0.6) -> Glyphs {
        let height = max(4, Int(h.rounded()))
        let key = "\(height):\(wide)"
        if let g = made[key] { return g }
        let g = Glyphs(device, height: height, wide: wide)
        made[key] = g
        return g
    }
    static func forget() { made = [:] }

    private init(_ device: MTLDevice, height: Int, wide: Double) {
        let width = max(3, Int((Double(height) * wide).rounded()))
        let font = NSFont.monospacedSystemFont(ofSize: (Double(height) * 0.86).rounded(), weight: .medium) as CTFont
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        // Canvas's textBaseline 'middle' at 54% down the cell: the em box's middle there.
        let baselineFromTop = Double(height) * 0.54 + (ascent - descent) / 2
        func draw(_ ctx: CGContext, _ ch: Character, _ x: Double) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(ch), attributes: [.font: font,
                .foregroundColor: NSColor.white.cgColor]) as CFAttributedString)
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.textPosition = CGPoint(x: x + (Double(width) - w) / 2, y: Double(height) - baselineFromTop)
            CTLineDraw(line, ctx)
        }
        func context(_ w: Int) -> CGContext {
            let c = CGContext(data: nil, width: w, height: height, bitsPerComponent: 8, bytesPerRow: w,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            c.setShouldSmoothFonts(false)
            c.setAllowsAntialiasing(true)
            c.setShouldAntialias(true)
            return c
        }
        let scratch = context(width)
        var ink: [(Character, Int)] = Glyphs.candidates.map { ch in
            scratch.clear(CGRect(x: 0, y: 0, width: width, height: height))
            scratch.setFillColor(gray: 0, alpha: 1)
            scratch.fill(CGRect(x: 0, y: 0, width: width, height: height))
            draw(scratch, ch, 0)
            let data = scratch.data!.assumingMemoryBound(to: UInt8.self)
            var sum = 0
            for i in 0..<(width * height) { sum += Int(data[i]) }
            return (ch, sum)
        }
        ink.sort { $0.1 < $1.1 }
        let most = max(1, ink.last!.1)
        var kept = [ink[0]]
        for step in 1..<Glyphs.steps {
            let want = Double(most) * Double(step) / Double(Glyphs.steps - 1)
            var best: (Character, Int)?
            for g in ink where !kept.contains(where: { $0.0 == g.0 }) && g.1 > kept.last!.1 {
                if best == nil || abs(Double(g.1) - want) < abs(Double(best!.1) - want) { best = g }
            }
            if let best { kept.append(best) }
        }
        let strip = context(width * kept.count)
        strip.setFillColor(gray: 0, alpha: 1)
        strip.fill(CGRect(x: 0, y: 0, width: width * kept.count, height: height))
        for (k, g) in kept.enumerated() { draw(strip, g.0, Double(k * width)) }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width * kept.count, height: height, mipmapped: false)
        desc.usage = .shaderRead
        let tex = device.makeTexture(descriptor: desc)!
        tex.replace(region: MTLRegionMake2D(0, 0, width * kept.count, height), mipmapLevel: 0, withBytes: strip.data!, bytesPerRow: width * kept.count)
        self.width = width
        self.height = height
        self.count = kept.count
        self.texture = tex
    }
}

// MARK: - The effects canvas

/// portfolio.js's switch canvas, as the eye uses it: what is drawn is worked out on a grid of
/// character cells (premultiplied, added together), and the screen pass draws each cell as a
/// character over the eye.
final class Effects {
    struct Ripple { let x: Double, y: Double, high: Bool }
    struct Gather {
        let cx: Double, cy: Double, iris: Double, irisX: Double, irisY: Double, irisR: Double
        let cell: Double, cols: Int, rows: Int
        var from: [Float], angle: [Float], arrive: [Float], wind: [Float], cold: [Bool]
    }
    enum Kind { case ripple(Ripple), gather(Gather) }
    struct Job { let start: Double, duration: Double, kind: Kind }

    private(set) var jobs: [Job] = []
    var active: Bool { !jobs.isEmpty }
    var w = 1.0, h = 1.0, cellW = 1.0, cellH = 1.0
    var cols = 1, rows = 1
    // Premultiplied colour and alpha per cell, added together, then made into bytes.
    private var accum: [SIMD4<Float>] = []
    private(set) var bytes: [UInt8] = []
    /// The swirl's own grid, kept between frames rather than made each one.
    private var gatherGrid: [SIMD4<UInt8>] = []

    func size(w: Double, h: Double, cellW: Double, cellH: Double, cols: Int, rows: Int) {
        self.w = w; self.h = h; self.cellW = cellW; self.cellH = cellH; self.cols = cols; self.rows = rows
        accum = [SIMD4<Float>](repeating: .zero, count: cols * rows)
        bytes = [UInt8](repeating: 0, count: cols * rows * 4)
    }

    static let DOTS: [SIMD3<Float>] = [[158, 107, 255], [255, 92, 184], [140, 140, 255], [206, 190, 255], [120, 70, 220]]

    func ripple(x: Double, y: Double, high: Bool = true, duration: Double = 1900) {
        jobs.append(Job(start: nowMs(), duration: duration, kind: .ripple(Ripple(x: x, y: y, high: high))))
    }

    func gather(irisX: Double, irisY: Double, irisR: Double, ms: Double) {
        let cell = max(6, (sqrt(w * h / 18000)).rounded())
        let cols = Int(ceil(w / cell)), rows = Int(ceil(h / cell))
        let cx = irisX / cell, cy = irisY / cell, iris = irisR / cell
        let reach = hypot(max(cx, Double(cols) - cx), max(cy, Double(rows) - cy))
        let count = min(4200, Int((Double(cols * rows) * 0.2).rounded()))
        var g = Gather(cx: cx, cy: cy, iris: iris, irisX: irisX, irisY: irisY, irisR: irisR, cell: cell, cols: cols, rows: rows,
                       from: [], angle: [], arrive: [], wind: [], cold: [])
        g.from.reserveCapacity(count); g.angle.reserveCapacity(count); g.arrive.reserveCapacity(count)
        g.wind.reserveCapacity(count); g.cold.reserveCapacity(count)
        for _ in 0..<count {
            g.from.append(Float(iris * 0.3 + sqrt(rnd()) * reach))
            g.angle.append(Float(rnd() * .pi * 2))
            g.arrive.append(Float(0.45 + rnd() * 0.4))
            g.wind.append(Float(1.3 + rnd() * 0.9))
            g.cold.append(rnd() < 0.14)
        }
        jobs.append(Job(start: nowMs(), duration: ms, kind: .gather(g)))
    }

    /// Works out this frame's grid; false once nothing is left to draw.
    func step() -> Bool {
        guard !jobs.isEmpty else { return false }
        let n = cols * rows
        accum.withUnsafeMutableBufferPointer { acc in
            acc.update(repeating: .zero)
            let now = nowMs()
            jobs = jobs.filter { job in
                let t = (now - job.start) / job.duration
                if t < 0 { return true }
                let k = min(1, t)
                switch job.kind {
                case .ripple(let r): drawRipple(r, k, acc)
                case .gather(let g): drawGather(g, k, acc)
                }
                return t < 1
            }
            bytes.withUnsafeMutableBytes { raw in
                let out = raw.bindMemory(to: SIMD4<UInt8>.self)
                for i in 0..<n {
                    let v = acc[i]
                    let a = min(1, v.w)
                    if a * 255 < 6 { out[i] = .zero; continue }
                    let c = simd_min(SIMD3<Float>(v.x, v.y, v.z) / a * 255, SIMD3<Float>(repeating: 255))
                    out[i] = SIMD4<UInt8>(UInt8(c.x), UInt8(c.y), UInt8(c.z), UInt8(a * 255))
                }
            }
        }
        return true
    }

    /// `c` in 0...255.
    @inline(__always)
    private static func add(_ acc: UnsafeMutableBufferPointer<SIMD4<Float>>, _ i: Int, _ c: SIMD3<Float>, _ alpha: Float) {
        guard alpha > 0.001 else { return }
        let p = c / 255 * alpha
        acc[i] += SIMD4<Float>(p.x, p.y, p.z, alpha)
    }

    /// The columns whose centres fall within [x0, x1] (points), clamped to the grid.
    @inline(__always)
    private func columns(_ x0: Float, _ x1: Float) -> Range<Int> {
        let cw = Float(cellW)
        let lo = max(0, Int((x0 / cw - 0.5).rounded(.up)))
        let hi = min(cols - 1, Int((x1 / cw - 0.5).rounded(.down)))
        return lo <= hi ? lo..<(hi + 1) : 0..<0
    }

    /// The ripple a press sends out (portfolio.js, ripple): at High a flash where it landed and
    /// six rings, each fainter and later, drawn with 'lighter'. Only the cells each ring and the
    /// flash can touch are visited.
    private func drawRipple(_ r: Ripple, _ t: Double, _ acc: UnsafeMutableBufferPointer<SIMD4<Float>>) {
        let reach = hypot(max(r.x, w - r.x), max(r.y, h - r.y)) * 1.05
        let rings = r.high ? 6 : 3, gap = 0.1
        let s = Float((cellW + cellH) / 2)
        let rx = Float(r.x), ry = Float(r.y), cw = Float(cellW), ch = Float(cellH)
        let glowOn = r.high && t < 0.45
        let gk = Float(t / 0.45), gR = Float(reach) * (0.08 + 0.3 * gk)
        if glowOn {
            let a0 = (1 - gk) * 0.8, a1 = (1 - gk) * 0.3
            let inner: SIMD3<Float> = [255, 236, 250], mid: SIMD3<Float> = [176, 130, 255], outer: SIMD3<Float> = [120, 70, 220]
            for j in 0..<rows {
                let y = (Float(j) + 0.5) * ch, dy = y - ry
                guard abs(dy) < gR else { continue }
                let half = (gR * gR - dy * dy).squareRoot()
                for i in columns(rx - half, rx + half) {
                    let x = (Float(i) + 0.5) * cw
                    let d = ((x - rx) * (x - rx) + dy * dy).squareRoot()
                    guard d < gR else { continue }
                    let p = d / gR
                    if p < 0.4 {
                        let q = p / 0.4
                        Effects.add(acc, j * cols + i, inner + (mid - inner) * q, a0 + (a1 - a0) * q)
                    } else {
                        let q = (p - 0.4) / 0.6
                        Effects.add(acc, j * cols + i, mid + (outer - mid) * q, a1 * (1 - q))
                    }
                }
            }
        }
        for i in 0..<rings {
            let k = (t - Double(i) * gap) / (1 - Double(rings - 1) * gap)
            if k <= 0 || k >= 1 { continue }
            let idx = i % Effects.DOTS.count == 0 ? 3 : i % Effects.DOTS.count
            let radius = Float(reach * (1 - pow(1 - k, 3)))
            let lw = Float(1 + (r.high ? 9 : 6) * (1 - k) / (1 + Double(i) * 0.5))
            let colour = Effects.DOTS[idx]
            let alpha = Float(pow(1 - k, 1.4) * (0.7 - Double(i) * 0.08))
            let band = lw / 2 + s
            let outerR = radius + band, innerR = max(0, radius - band)
            for j in 0..<rows {
                let y = (Float(j) + 0.5) * ch, dy = y - ry, dy2 = dy * dy
                guard abs(dy) <= outerR else { continue }
                let xo = (outerR * outerR - dy2).squareRoot()
                let xi = innerR > abs(dy) ? (innerR * innerR - dy2).squareRoot() : 0
                // Left and right of the centre (one span when the row cuts the ring's hole not at all).
                let spans: (Range<Int>, Range<Int>) = xi > 0
                    ? (columns(rx - xo, rx - xi), columns(rx + xi, rx + xo))
                    : (columns(rx - xo, rx + xo), 0..<0)
                for span in [spans.0, spans.1] {
                    for c in span {
                        let x = (Float(c) + 0.5) * cw
                        let d = ((x - rx) * (x - rx) + dy2).squareRoot()
                        let dist = abs(d - radius)
                        if dist > band { continue }
                        let overlap = max(0, min(dist + s / 2, lw / 2) - max(dist - s / 2, -lw / 2))
                        Effects.add(acc, j * cols + c, colour, alpha * overlap / s)
                    }
                }
            }
        }
    }

    @inline(__always)
    private static func irisColour(_ k: Float) -> SIMD3<Float> {
        @inline(__always) func mixed(_ a: Float, _ b: Float, _ s: Float) -> Float { a + (b - a) * s }
        if k < 0.6 { let s = k / 0.6; return [255, mixed(205, 128, s), mixed(240, 214, s)] }
        if k < 1.3 { let s = (k - 0.6) / 0.7; return [mixed(255, 189, s), 128, mixed(214, 255, s)] }
        let s = min(1, (k - 1.3) / 2)
        return [mixed(189, 206, s), mixed(128, 190, s), 255]
    }

    /// The eye's own dots drawn in to its pupil as it comes alive (portfolio.js, pourIntoIris),
    /// each on its own winding way in, and a flash in the pupil at the end.
    private func drawGather(_ g: Gather, _ t: Double, _ acc: UnsafeMutableBufferPointer<SIMD4<Float>>) {
        let swell = Float(min(1, t / 0.1))
        let tf = Float(t)
        let n = g.cols * g.rows
        if gatherGrid.count != n { gatherGrid = [SIMD4<UInt8>](repeating: .zero, count: n) }
        let cyan: SIMD3<Float> = [140, 140, 255]
        let gcx = Float(g.cx), gcy = Float(g.cy), iris = Float(g.iris)
        gatherGrid.withUnsafeMutableBufferPointer { grid in
            grid.update(repeating: .zero)
            g.from.withUnsafeBufferPointer { from in
            g.angle.withUnsafeBufferPointer { angle in
            g.arrive.withUnsafeBufferPointer { arrive in
            g.wind.withUnsafeBufferPointer { wind in
            g.cold.withUnsafeBufferPointer { cold in
                for i in 0..<from.count {
                    for tail in 0..<6 {
                        let s = min(1, max(0, tf - Float(tail) * 0.02) / arrive[i])
                        if s >= 1 { break }
                        let r = max(0.4, from[i] * powf(1 - s, 1.7))
                        let a = angle[i] + tf * 2.4 + wind[i] * logf(from[i] / r)
                        let colour = cold[i] ? cyan : Effects.irisColour(r / iris)
                        let alpha = (235 * swell * (1 - Float(tail) * 0.15)).rounded()
                        let px = Int((gcx + cosf(a) * r).rounded()), py = Int((gcy + sinf(a) * r).rounded())
                        if px < 0 || py < 0 || px >= g.cols || py >= g.rows { continue }
                        let o = py * g.cols + px
                        if Float(grid[o].w) >= alpha { continue }
                        grid[o] = SIMD4<UInt8>(UInt8(colour.x), UInt8(colour.y), UInt8(colour.z), UInt8(alpha))
                    }
                }
            }}}}}
            let flashOn = t > 0.7
            let fk = Float((t - 0.7) / 0.3), fR = Float(g.irisR) * (0.3 + fk)
            let ix = Float(g.irisX), iy = Float(g.irisY), cw = Float(cellW), ch = Float(cellH), gc = Float(g.cell)
            let hot: SIMD3<Float> = [255, 240, 250], cool: SIMD3<Float> = [189, 128, 255]
            for j in 0..<rows {
                let y = (Float(j) + 0.5) * ch
                let gy = Int(y / gc)
                let dy = y - iy
                for i in 0..<cols {
                    let x = (Float(i) + 0.5) * cw
                    let cell = j * cols + i
                    let gx = Int(x / gc)
                    if gx < g.cols && gy < g.rows {
                        let v = grid[gy * g.cols + gx]
                        if v.w > 0 { Effects.add(acc, cell, SIMD3<Float>(Float(v.x), Float(v.y), Float(v.z)), Float(v.w) / 255) }
                    }
                    if flashOn {
                        let d = ((x - ix) * (x - ix) + dy * dy).squareRoot()
                        if d < fR {
                            let q = d / fR
                            Effects.add(acc, cell, hot + (cool - hot) * q, fk * 0.95 * (1 - q))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - The eye

final class EyeModel {
    // ego.js's measures.
    static let DOUBLE_PRESS_MS = 450.0, SETTLE_MS = 900.0
    static let BIRTH_S = 5.0, GATHER_MS = 600.0, FRENZY_S = 0.5
    static let MOST_YAW = 0.72, MOST_PITCH = 0.3
    static let ROUSE_MS = 2000.0, LULL_MS = 2600.0
    static let DETAIL = 2.0
    /// How many cells the eye is worked out on, each way, for every one of Low's: High's two,
    /// or Medium's one and a half when it is drawn Efficient (its characters coarser too).
    var detail = DETAIL
    static func turnFor(_ offset: Double, _ most: Double) -> Double { clamp(asin(clamp(offset, -1, 1)), -most, most) }
    static func lift(_ age: Double) -> Double {
        age < 150 ? 0 : age < 420 ? 0.3 * smooth(150, 420, age) : age < 540 ? 0.3 - 0.18 * smooth(420, 540, age) : 0.12 + 0.88 * smooth(540, 980, age)
    }
    static func droop(_ age: Double) -> Double {
        age < 700 ? 1 - 0.55 * smooth(0, 700, age) : age < 900 ? 0.45 + 0.15 * smooth(700, 900, age) : 1 - (0.4 + 0.6 * smooth(900, 1500, age))
    }

    // The screen, in points, and the cells it is worked out on.
    var width = 1.0, height = 1.0
    var cols = 1, rows = 1, cell = 4.0, cx = 0.0, cy = 0.0, A = 0.0, upper = 0.0, lower = 0.0, irisR = 0.0, ball = 1.0, tall = 0.0
    var mostYaw = MOST_YAW, coarse = 3.0
    var restVmax = 1.0, restBeam = 1.0

    var yaw = 0.0, pitch = 0.0, wantYaw = 0.0, wantPitch = 0.0, pointerX = 0.0, pointerY = 0.0, pointerSeen = false, pointerAt = -1e9
    var open = 1.0, blinkAt = -1.0, nextBlink = 3.0, secondBlink = false, nextLook = 1.0, shockAt = -9.0, glitchUntil = -1.0, nextGlitch = 6.0
    var followUntil = 0.0, followAmount = 0.0, lastPress = -1e9, pupil = 0.0
    var shownAt = 0.0, wakeAt = -1.0, wakeDarts = 0, wakeX = 0.0, wakeY = 0.0, birthStart = -Double.infinity, born = 1.0, woke = true
    var gatherAt = -1.0, frenzyUntil = -1.0
    var yawVelocity = 0.0, pitchVelocity = 0.0
    var asleep = false, rouseAt = -1.0, lullAt = -1.0, blank = 0.0, skin = 0.0, sleep = 0.0
    var clock = 0.0
    // Asleep it strains to get out.
    var strainFrom = 0.0, strainRise = 1.4, strainSpot = 0.0, nextStrain = 2.0, slamJolted = true
    static let STRAIN_HOLD = 0.35, STRAIN_SLAM = 0.12, SLAM_FADE = 0.45
    // What the page did round its canvas.
    var popAt = -1.0, popOrigin = (x: 0.0, y: 0.0), joltAt = -1.0
    // The wallpaper's own rule: shut again after this long without a click.
    var sleepMs = 20000.0
    var lullDue = Double.infinity

    let effects = Effects()

    func size(width: Double, height: Double) {
        self.width = max(320, width)
        self.height = max(320, height)
        let w = self.width, h = self.height
        tall = smooth(0.9, 1.4, h / w)
        let shaped = { (wide: Double, narrow: Double) in wide + (narrow - wide) * self.tall }
        coarse = max(3, sqrt(w * h / 100000))
        cell = coarse / detail
        cols = Int(ceil(w / cell))
        rows = Int(ceil(h / cell))
        // In the middle of the screen, as the wallpaper has it.
        cx = Double(cols) * 0.5
        cy = Double(rows) * 0.5
        A = min(Double(cols) * shaped(0.62, 0.86), Double(rows) * 1.55)
        upper = Double(rows) * shaped(0.44, 0.3)
        lower = Double(rows) * shaped(0.38, 0.25)
        irisR = min(Double(rows) * shaped(0.36, 0.2), A * 0.52)
        ball = max(A * 0.8, upper * 1.25, irisR * 2.1)
        mostYaw = min(EyeModel.MOST_YAW, asin(clamp((min(cx, Double(cols) - cx) - irisR * 0.35) / ball, 0, 1)))
        restVmax = max(w, h) / 100 / cell
        restBeam = min(30 * restVmax, 0.38 * w / cell)
    }

    /// As the page first has it: asleep, shut and dim, until a click.
    func showAsleep() {
        followUntil = 0; lastPress = -1e9; shownAt = nowMs()
        gatherAt = -1; frenzyUntil = -1
        yaw = 0; pitch = 0; wantYaw = 0; wantPitch = 0; followAmount = 0; pupil = 0
        yawVelocity = 0; pitchVelocity = 0
        asleep = true; rouseAt = -1; lullAt = -1
        wakeX = cx * cell; wakeY = cy * cell
        birthStart = .infinity; born = 0; open = 0
        blank = 1; skin = 1; sleep = 1
        wakeAt = .infinity; shockAt = .infinity; nextLook = .infinity; nextBlink = .infinity
        woke = false
        lullDue = .infinity
    }

    // MARK: Clicks and the pointer

    func pointer(x: Double, y: Double) {
        pointerX = x; pointerY = y; pointerSeen = true; pointerAt = nowMs()
    }

    /// A click on the desktop, in points from the top left.
    func press(x: Double, y: Double) {
        pointer(x: x, y: y)
        let now = nowMs()
        if asleep {
            // Roused: a ripple out from the click, and the lids come up.
            effects.ripple(x: x, y: y)
            asleep = false
            rouseAt = now
            birthStart = now + EyeModel.ROUSE_MS
            lullDue = now + sleepMs
            return
        }
        // Shutting, or still coming up: nothing to answer yet.
        if lullAt >= 0 { return }
        lullDue = now + sleepMs
        guard born >= 1, woke, now - shownAt >= EyeModel.SETTLE_MS, clock >= wakeAt else { return }
        let ex = x / cell - cx, ey = y / cell - cy
        let onEye = pow(ex / A, 2) + pow(ey / (ey < 0 ? upper : lower), 2) <= 1
        if onEye && now - lastPress < EyeModel.DOUBLE_PRESS_MS {
            // Pressed twice: it follows the pointer until you go to another app (stopFollowing).
            followUntil = .infinity
            shockAt = clock
            lastPress = -1e9
            return
        }
        lastPress = onEye ? now : -1e9
        // Pressed once, open: a smaller ripple from where it landed, a ring through the eye,
        // a start, and a look at whoever pressed.
        effects.ripple(x: x, y: y, high: false, duration: 1300)
        shockAt = clock
        glitchUntil = clock + 0.12
        pupil = -0.14
        if now >= followUntil {
            wantYaw = EyeModel.turnFor((x / cell - cx) / ball, mostYaw)
            wantPitch = EyeModel.turnFor((y / cell - cy) / ball, EyeModel.MOST_PITCH)
            nextLook = clock + 1.1
        }
    }

    /// Following the pointer (after a double-click on it), with no end of its own.
    var following: Bool { followUntil > nowMs() }

    /// Another app came forward: it stops following and goes back to looking about, and its
    /// sleep timer starts afresh from now.
    func stopFollowing() {
        guard following else { return }
        followUntil = 0
        nextLook = clock + 0.6
        if !asleep, lullAt < 0 { lullDue = nowMs() + sleepMs }
    }

    /// Nobody has clicked for a while: its lids droop and it falls asleep.
    private func lull() -> Bool {
        guard !asleep, woke, rouseAt < 0, lullAt < 0 else { return false }
        lullAt = nowMs()
        blinkAt = -1
        nextBlink = .infinity; nextLook = .infinity
        wantYaw = 0; wantPitch = 0
        followUntil = 0
        return true
    }

    // MARK: Each frame (ego.js update())

    private func restingGaze() -> (yaw: Double, pitch: Double, delay: Double) {
        let glance = rnd()
        let limit = { (v: Double, r: Double) in max(-r, min(r, v)) }
        let my = mostYaw, mp = EyeModel.MOST_PITCH
        return (
            glance < 0.2 ? (rnd() - 0.5) * my * 0.2 : glance < 0.8 ? limit(wantYaw + (rnd() - 0.5) * my * 0.65, my * 0.85) : (rnd() * 2 - 1) * my * 0.85,
            glance < 0.2 ? (rnd() - 0.5) * mp * 0.2 : glance < 0.8 ? limit(wantPitch + (rnd() - 0.5) * mp * 0.5, mp * 0.7) : (rnd() * 2 - 1) * mp * 0.7,
            650 + pow(rnd(), 2) * 1900
        )
    }

    var irisAt: (x: Double, y: Double, r: Double) {
        let across = width / Double(cols), down = height / Double(rows)
        return ((cx + ball * sin(yaw) * cos(pitch)) * across, (cy + ball * sin(pitch)) * down, irisR * across)
    }

    /// Whether anything is moving that needs frames (asleep, the line still does).
    func update(dt: Double) {
        clock += dt
        let t = clock, now = nowMs()
        // While it follows you it stays awake.
        if now < followUntil { lullDue = max(lullDue, now + sleepMs) }
        if now >= lullDue {
            if lull() { lullDue = .infinity } else if asleep { lullDue = .infinity } else { lullDue = now + 1000 }
        }
        let fixed = now < followUntil
        followAmount += ((fixed ? 1 : 0) - followAmount) * min(1, dt * 4)
        if fixed && pointerSeen {
            wantYaw = EyeModel.turnFor((pointerX / cell - cx) / ball, mostYaw)
            wantPitch = EyeModel.turnFor((pointerY / cell - cy) / ball, EyeModel.MOST_PITCH)
        } else if t > nextLook && wakeDarts > 0 {
            let first = wakeDarts == 4
            let side = wakeDarts % 2 == 1 ? 0.8 : -1
            wantYaw = first ? EyeModel.turnFor((wakeX / cell - cx) / ball, mostYaw) : side * mostYaw
            wantPitch = first ? EyeModel.turnFor((wakeY / cell - cy) / ball, EyeModel.MOST_PITCH) : (rnd() * 2 - 1) * EyeModel.MOST_PITCH
            wakeDarts -= 1
            nextLook = t + (t < frenzyUntil ? 0.09 + rnd() * 0.08 : 0.34)
        } else if t > nextLook {
            let g = restingGaze()
            wantYaw = g.yaw; wantPitch = g.pitch
            nextLook = t + g.delay / 1000
        }
        let rate = t < frenzyUntil ? 28.0 : fixed ? 15 : wakeDarts > 0 || t - wakeAt < 1.4 ? 22 : 12
        let decay = exp(-rate * dt)
        let yawOffset = yaw - wantYaw, pitchOffset = pitch - wantPitch
        let yawStep = (yawVelocity + rate * yawOffset) * dt
        let pitchStep = (pitchVelocity + rate * pitchOffset) * dt
        yaw = wantYaw + (yawOffset + yawStep) * decay
        pitch = wantPitch + (pitchOffset + pitchStep) * decay
        yawVelocity = (yawVelocity - rate * yawStep) * decay
        pitchVelocity = (pitchVelocity - rate * pitchStep) * decay
        let wantPupil = 0.03 * sin(t * 0.4) + (fixed ? -0.1 : 0)
        pupil += (wantPupil - pupil) * min(1, dt * 2.4)
        if blinkAt < 0 && t > nextBlink {
            blinkAt = t
            secondBlink = rnd() < 0.22
            nextBlink = t + 2.4 + rnd() * 5
        }
        born = min(1, max(0, (now - birthStart) / (EyeModel.BIRTH_S * 1000)))
        if rouseAt >= 0 {
            let age = now - rouseAt
            open = age < EyeModel.ROUSE_MS ? EyeModel.lift(age) : 1
            skin = 1 - smooth(1050, 1750, age)
            blank = 1 - smooth(0, 450, age - EyeModel.ROUSE_MS)
            sleep = 1 - smooth(0, 900, age)
            if blank <= 0 { rouseAt = -1 }
        }
        if lullAt >= 0 {
            let age = now - lullAt
            open = EyeModel.droop(age)
            sleep = smooth(1300, EyeModel.LULL_MS, age)
            if age >= EyeModel.LULL_MS { settleAsleep() }
            return
        }
        if !woke && born >= 1 {
            if gatherAt < 0 {
                gatherAt = now
                let at = irisAt
                effects.gather(irisX: at.x, irisY: at.y, irisR: at.r, ms: EyeModel.GATHER_MS)
            } else if now - gatherAt >= EyeModel.GATHER_MS {
                woke = true
                wakeAt = t; shockAt = t
                glitchUntil = t + 0.4
                nextLook = t
                nextBlink = t + 2.5
                pupil = -0.18
                frenzyUntil = t + EyeModel.FRENZY_S
                wakeDarts = 6
                // It stays open this long from the moment it is awake, not from the click
                // that started it building.
                lullDue = now + sleepMs
                let at = irisAt
                popAt = now
                popOrigin = (at.x, at.y)
            }
        }
        if blinkAt >= 0 {
            let age = max(0, t - blinkAt)
            if age < 0.11 { open = 1 - 0.96 * (age / 0.11) }
            else if age < 0.15 { open = 0.04 }
            else if age < 0.34 { open = 0.04 + 0.96 * ((age - 0.15) / 0.19) }
            else {
                open = 1
                blinkAt = secondBlink ? t + 0.09 : -1
                secondBlink = false
            }
        }
        if t > nextGlitch {
            glitchUntil = t + 0.07 + rnd() * 0.16
            nextGlitch = t + 4 + rnd() * 7
        }
        if t < frenzyUntil {
            pupil = -0.2 + 0.24 * sin(t * 34)
            if rnd() < 0.5 { glitchUntil = t + 0.05 }
            if t - shockAt > 0.55 { shockAt = t }
        }
    }

    /// Asleep, as the page first has it, so a click rouses it as it did then.
    private func settleAsleep() {
        lullAt = -1
        rouseAt = -1
        asleep = true
        open = 0
        blank = 1; skin = 1; sleep = 1
        born = 0
        birthStart = .infinity
        woke = false
        gatherAt = -1
        followUntil = 0
        wakeAt = .infinity; shockAt = .infinity; nextLook = .infinity; nextBlink = .infinity
        nextStrain = clock + 3
        lullDue = .infinity
    }

    /// Coming back to the desktop after it was held still or hidden: the timer kept running all
    /// the while, so if it ran out meanwhile (or it was shutting when you left) it shuts now, in
    /// front of you, its lids drooping as they do. Otherwise it carries on, and shuts when the
    /// time that is left runs out.
    func catchUp() {
        guard !asleep else { return }
        let now = nowMs()
        if lullAt >= 0 {
            lullAt = now
        } else if woke && rouseAt < 0 && now >= lullDue {
            if lull() { lullDue = .infinity }
        }
    }

    func strainAt(_ t: Double) -> (Double, Double, Double) {
        guard asleep else { return (0, 0, 0) }
        if t >= nextStrain {
            strainFrom = t
            strainRise = 1.1 + rnd() * 0.9
            strainSpot = (rnd() * 2 - 1) * 0.45
            nextStrain = t + strainRise + EyeModel.STRAIN_HOLD + EyeModel.STRAIN_SLAM + (rnd() < 0.3 ? 0.5 : 1.8 + rnd() * 2.6)
            slamJolted = false
        }
        let k = t - strainFrom, shut = strainRise + EyeModel.STRAIN_HOLD
        if k < strainRise { return (pow(k / strainRise, 2), strainSpot, 0) }
        if k < shut { return (1, strainSpot, 0) }
        if !slamJolted {
            slamJolted = true
            joltAt = nowMs()
        }
        if k < shut + EyeModel.STRAIN_SLAM { return (1 - (k - shut) / EyeModel.STRAIN_SLAM, strainSpot, 1) }
        return (0, strainSpot, max(0, 1 - (k - shut - EyeModel.STRAIN_SLAM) / EyeModel.SLAM_FADE))
    }

    var isAwake: Bool { woke && !asleep && lullAt < 0 }
    /// How hard it strained on the last frame drawn.
    var lastStrain = 0.0
    /// And how bright the flash of being slammed shut was.
    var lastSlam = 0.0

    /// Whether anything is moving fast enough to want every frame.
    var busy: Bool {
        let now = nowMs()
        return effects.active || rouseAt >= 0 || lullAt >= 0 || (!asleep && !woke) || clock < frenzyUntil
            || now < followUntil || (shockAt.isFinite && clock - shockAt < 1) || popAt >= 0 || joltAt >= 0 || blinkAt >= 0
            || (asleep && lastSlam > 0.05)
    }
}

// MARK: - Drawing

/// One device, its three pipelines, shared by every screen's view.
final class EyeGPU {
    static let shared = EyeGPU()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let eye: MTLRenderPipelineState
    let letters: MTLRenderPipelineState
    let screen: MTLRenderPipelineState
    let down: MTLRenderPipelineState
    let cells: MTLRenderPipelineState
    let restCells: MTLRenderPipelineState
    let light: MTLRenderPipelineState
    let flow: MTLRenderPipelineState

    private init() {
        let device = MTLCreateSystemDefaultDevice()!
        self.device = device
        queue = device.makeCommandQueue()!
        let library = try! device.makeLibrary(source: EyeShaders.source, options: nil)
        let pipe = { (fragment: String, format: MTLPixelFormat) -> MTLRenderPipelineState in
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "fullQuad")
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            return try! device.makeRenderPipelineState(descriptor: d)
        }
        eye = pipe("eye", .rgba8Unorm)
        letters = pipe("glow", .rgba8Unorm)
        screen = pipe("screen", .bgra8Unorm)
        down = pipe("down", .rgba8Unorm)
        cells = pipe("cells", .rgba16Float)
        restCells = pipe("restCells", .rgba16Float)
        light = pipe("light", .rgba16Float)
        flow = pipe("flow", .r16Float)
    }
}

/// How finely and how often the eye is drawn. Lowest first; the helper moves between them as
/// the rest of the Mac needs more or less (Helper.swift).
struct EyeQuality: Equatable {
    /// Of the screen's own pixels (0.5: half each way on a Retina screen).
    var scale: Double
    /// Cells the eye is worked out on, for each of Low's (High's 2, Medium's 1.5).
    var detail: Double
    /// Frames a second while something moves fast (waking, a ripple, following, shutting),
    /// and while it only sleeps or looks about.
    var busyFps: Int
    var idleFps: Int

    // Whatever of it can be seen always moves at 60 frames a second; what changes from level
    // to level is how finely it is drawn. Only the parts hidden behind windows are drawn
    // seldom (EyeView.visibleRects).
    static let levels: [EyeQuality] = [
        EyeQuality(scale: 0.5, detail: 1.25, busyFps: 60, idleFps: 60),
        EyeQuality(scale: 0.5, detail: 1.5, busyFps: 60, idleFps: 60),
        EyeQuality(scale: 0.5, detail: 2, busyFps: 60, idleFps: 60),
        EyeQuality(scale: 0.75, detail: 2, busyFps: 60, idleFps: 60),
        // Every pixel of a Retina screen.
        EyeQuality(scale: 1, detail: 2, busyFps: 60, idleFps: 60),
    ]
    static let full = levels.count - 1

    /// Roughly what it costs, against another level: the graphics card's work goes with the
    /// pixels, the eye's cells and the frames; the processor's mostly with the frames.
    var gpuWeight: Double { (scale * scale * 0.8 + 0.2 * (detail / 2) * (detail / 2)) * Double(busyFps) }
    var cpuWeight: Double { 0.4 + 0.6 * Double(busyFps) / 30 }
    /// Every pixel of a Retina screen (the lock screen's recording).
    static let sharp = EyeQuality(scale: 1, detail: 2, busyFps: 30, idleFps: 30)
}

final class EyeView: NSView {
    let model = EyeModel()
    private let gpu = EyeGPU.shared
    private var metal: CAMetalLayer { layer as! CAMetalLayer }
    private var link: CADisplayLink?
    private var lastFrame = 0.0

    // Made for a size, and given back when frozen.
    private var scene: MTLTexture?
    private var lettersTex: MTLTexture?
    /// Each level of lettersTex on its own, to draw the next smaller one from.
    private var lettersLevels: [MTLTexture] = []
    private var fxTex: MTLTexture?
    /// One texel per character cell: the eye's, and the sleeping line's.
    private var cellTex: MTLTexture?
    private var restTex: MTLTexture?
    /// The soft light, at a quarter of the screen's size.
    private var lightTex: MTLTexture?
    /// The aura over the skin, at a quarter of the eye's cells each way.
    private var flowTex: MTLTexture?
    private var glyphs: Glyphs?
    private var restGlyphs: Glyphs?
    private var ratio = 2.0, pxW = 1, pxH = 1
    private var builtFor = CGSize.zero
    private var frameCount = 0
    private var lastLightAt = 0.0
    private var wholeNext = true

    /// The parts of the screen that can be seen (no window over them), as fractions of it from
    /// the top left; nil for all of it. Only these are drawn every frame; the rest is drawn
    /// whole twice a second, so nothing is stale for long when a window moves off it.
    var visibleRects: [CGRect]? {
        didSet {
            // Something newly uncovered is drawn whole at once.
            if visibleRects != oldValue { wholeNext = true }
        }
    }

    /// How long the graphics card spent on the last frame.
    private(set) var gpuMs = 0.0
    /// Since it was made: frames drawn, and the graphics card's time on them.
    private(set) var gpuTotalMs = 0.0
    private(set) var framesDrawn = 0
    /// How finely and how often it is drawn.
    var quality = EyeQuality.levels[EyeQuality.full] {
        didSet {
            guard quality != oldValue else { return }
            model.detail = quality.detail
            if window != nil, quality.scale != oldValue.scale || quality.detail != oldValue.detail {
                rebuild()
                if paused || offScreen { drawFrame() }
            }
            applyRate()
        }
    }
    private var renderScale: Double { quality.scale }
    /// Paused: no frames asked for at all; the last one stays on the screen.
    private(set) var paused = false
    /// Off the screen (behind everything): no frames either, whatever the rules say.
    var offScreen = false { didSet { updateLink() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        model.detail = quality.detail
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }
    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer {
        let l = CAMetalLayer()
        l.device = gpu.device
        l.pixelFormat = .bgra8Unorm
        // Drawing only parts of it, the rest keeps what it had.
        l.framebufferOnly = false
        l.maximumDrawableCount = 2
        l.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // Drawn at fewer pixels than the screen has (Efficient), each is shown as a hard-edged
        // block, so the characters stay crisp rather than going soft.
        l.magnificationFilter = .nearest
        l.isOpaque = true
        l.backgroundColor = NSColor.black.cgColor
        return l
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { link?.invalidate(); link = nil; return }
        if link == nil {
            let l = displayLink(target: self, selector: #selector(step(_:)))
            l.add(to: .main, forMode: .common)
            link = l
            applyRate()
        }
        rebuild()
        model.showAsleep()
        updateLink()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if window != nil, newSize != builtFor { rebuild(); drawFrame() }
    }

    /// While nothing much is happening (asleep, or awake and only looking about) it draws at
    /// a third of the rate (10 a second of 30): its characters only flicker a few times a second anyway. Anything that
    /// moves fast (waking, a ripple, the swirl, following, shutting) gets the full rate.
    private var busyRate = true
    private func applyRate() {
        let f = Float(busyRate ? quality.busyFps : quality.idleFps)
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: f, maximum: f, preferred: f)
    }

    private func updateLink() {
        let stop = paused || offScreen
        if link?.isPaused == true && !stop {
            model.catchUp()
            lastFrame = 0
        }
        link?.isPaused = stop
    }

    func setPaused(_ on: Bool) {
        guard on != paused else { return }
        paused = on
        if !on { model.catchUp() }
        if !on && scene == nil { rebuild() }
        lastFrame = 0
        updateLink()
    }

    /// Paused, and everything but the frame on the screen given back.
    func freeze() {
        setPaused(true)
        // Marked empty first, so Metal hands the memory back rather than keeping it for reuse.
        for tex in [scene, lettersTex, fxTex, cellTex, restTex, lightTex, flowTex] { _ = tex?.setPurgeableState(.empty) }
        lightTex = nil
        flowTex = nil
        scene = nil
        cellTex = nil
        restTex = nil
        lettersTex = nil
        lettersLevels = []
        fxTex = nil
    }

    private func rebuild() {
        guard let screen = window?.screen ?? NSScreen.main else { return }
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        builtFor = size
        ratio = min(screen.backingScaleFactor, 2) * renderScale
        pxW = Int((size.width * ratio).rounded())
        pxH = Int((size.height * ratio).rounded())
        metal.contentsScale = ratio
        metal.drawableSize = CGSize(width: pxW, height: pxH)
        model.size(width: size.width, height: size.height)
        let device = gpu.device
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: model.cols, height: model.rows, mipmapped: false)
        sd.usage = [.renderTarget, .shaderRead]
        sd.storageMode = .private
        scene = device.makeTexture(descriptor: sd)
        // The characters at half size, for the light only: the screen gets them stamped straight
        // on at full size (SCREEN), so no full-size copy of them is ever written or read.
        let ld = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: max(1, pxW / 2), height: max(1, pxH / 2), mipmapped: true)
        // The light reads no finer than its shift and no coarser than three levels past it.
        ld.mipmapLevelCount = min(ld.mipmapLevelCount, Int(ceil(log2(model.coarse * ratio) + 2)) + 2)
        ld.usage = [.renderTarget, .shaderRead]
        ld.storageMode = .private
        let letters = device.makeTexture(descriptor: ld)
        lettersTex = letters
        lettersLevels = (0..<(letters?.mipmapLevelCount ?? 0)).compactMap {
            letters?.makeTextureView(pixelFormat: .rgba8Unorm, textureType: .type2D, levels: $0..<($0 + 1), slices: 0..<1)
        }
        // High's characters: three of its cells tall, at least 7 points, on the screen's pixels.
        let g = Glyphs.make(device, height: max(7, model.cell * 3) * ratio)
        glyphs = g
        restGlyphs = Glyphs.make(device, height: 3.5 * ratio, wide: 0.55)
        let fxCols = Int(ceil(Double(pxW) / Double(g.width))), fxRows = Int(ceil(Double(pxH) / Double(g.height)))
        model.effects.size(w: model.width, h: model.height, cellW: Double(g.width) / ratio, cellH: Double(g.height) / ratio, cols: fxCols, rows: fxRows)
        let fd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: fxCols, height: fxRows, mipmapped: false)
        fd.usage = .shaderRead
        fxTex = device.makeTexture(descriptor: fd)
        let flowD = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: (model.cols + 3) / 4, height: (model.rows + 3) / 4, mipmapped: false)
        flowD.usage = [.renderTarget, .shaderRead]
        flowD.storageMode = .private
        flowTex = device.makeTexture(descriptor: flowD)
        let qd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, pxW / 4), height: max(1, pxH / 4), mipmapped: false)
        qd.usage = [.renderTarget, .shaderRead]
        qd.storageMode = .private
        lightTex = device.makeTexture(descriptor: qd)
        wholeNext = true
        let rg = restGlyphs!
        for (grid, gw, gh) in [(0, g.width, g.height), (1, rg.width, rg.height)] {
            let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                              width: Int(ceil(Double(pxW) / Double(gw))), height: Int(ceil(Double(pxH) / Double(gh))), mipmapped: false)
            cd.usage = [.renderTarget, .shaderRead]
            cd.storageMode = .private
            if grid == 0 { cellTex = device.makeTexture(descriptor: cd) } else { restTex = device.makeTexture(descriptor: cd) }
        }
    }

    /// Frame pacing, for measuring: frames that came later than one and a half frames, and the
    /// longest the main thread spent on one.
    private(set) var lateFrames = 0
    private(set) var stepMsMax = 0.0
    private(set) var stepMsTotal = 0.0
    private(set) var steps = 0
    func resetPacing() { lateFrames = 0; stepMsMax = 0; stepMsTotal = 0; steps = 0 }

    @objc private func step(_ link: CADisplayLink) {
        let began = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - began) * 1000
            stepMsMax = max(stepMsMax, ms)
            stepMsTotal += ms
            steps += 1
        }
        let now = link.timestamp
        if lastFrame > 0, now - lastFrame > 1.5 / Double(busyRate ? quality.busyFps : quality.idleFps) { lateFrames += 1 }
        let dt = lastFrame > 0 ? min(0.2, now - lastFrame) : 1.0 / Double(quality.busyFps)
        lastFrame = now
        model.update(dt: dt)
        drawFrame()
        let busy = model.busy
        if busy != busyRate {
            busyRate = busy
            applyRate()
        }
    }

    /// Renders one frame now, into the screen or into `into`.
    @discardableResult
    func drawFrame(into target: MTLTexture? = nil) -> Bool {
        guard let scene, let lettersTex, let fxTex, let cellTex, let restTex, let lightTex, let flowTex, let glyphs, let restGlyphs else { return false }
        let m = model
        let t = m.clock
        let now = nowMs()
        guard let cmd = gpu.queue.makeCommandBuffer() else { return false }
        // Only what can be seen, but all of it twice a second, and when asked for a picture.
        frameCount += 1
        let every = max(2, quality.busyFps / 2)
        let whole = target != nil || wholeNext || visibleRects == nil || frameCount % every == 0
        wholeNext = false
        let rects: [CGRect]? = whole ? nil : visibleRects
        // How far the light off a character reaches, in the screen's pixels: what feeds the
        // parts that can be seen is drawn that much wider.
        let reach = 72.0 * ratio / 2
        let widen = { (t: MTLTexture) in reach * Double(t.width) / Double(self.pxW) + 2 }

        // EYE
        let ys = sin(m.yaw), yc = cos(m.yaw), ps = sin(m.pitch), pc = cos(m.pitch)
        let lookX = m.ball * ys * pc, lookY = m.ball * ps
        let shock = t - m.shockAt, shocking = shock >= 0 && shock < 1
        var eu: [Float] = [
            Float(m.cols), Float(m.rows), Float(m.cx), Float(m.cy), Float(m.cx + lookX), Float(m.cy + lookY),
            Float(lookX * 0.05), Float(lookY * 0.2), Float(m.A), Float(m.upper), Float(m.lower),
            Float(yc), Float(-ys * ps), Float(ys * pc), 0, Float(pc), Float(ps), Float(-ys), Float(-yc * ps), Float(yc * pc),
            Float(m.ball), Float(asin(m.irisR / m.ball)), Float(m.irisR), Float(t), Float(m.open), Float(m.pupil),
            Float(shocking ? shock : -1), Float(m.tall), Float(m.followAmount), Float(m.born), Float(m.blank), Float(m.skin), Float(m.sleep)
        ]
        let awakeAtAll = m.sleep < 0.999
        let lineAtAll = m.sleep > 0.001
        let fp = MTLRenderPassDescriptor()
        fp.colorAttachments[0].texture = flowTex
        fp.colorAttachments[0].loadAction = rects == nil ? .dontCare : .load
        fp.colorAttachments[0].storeAction = .store
        if awakeAtAll, let enc = cmd.makeRenderCommandEncoder(descriptor: fp) {
            enc.setRenderPipelineState(gpu.flow)
            enc.setFragmentBytes(&eu, length: eu.count * 4, index: 0)
            draw(enc, flowTex, rects: rects, margin: widen(flowTex) + 1)
            enc.endEncoding()
        }
        let ep = MTLRenderPassDescriptor()
        ep.colorAttachments[0].texture = scene
        ep.colorAttachments[0].loadAction = rects == nil ? .dontCare : .load
        ep.colorAttachments[0].storeAction = .store
        if awakeAtAll, let enc = cmd.makeRenderCommandEncoder(descriptor: ep) {
            enc.setRenderPipelineState(gpu.eye)
            enc.setFragmentBytes(&eu, length: eu.count * 4, index: 0)
            enc.setFragmentTexture(flowTex, index: 0)
            draw(enc, scene, rects: rects, margin: widen(scene) + 2)
            enc.endEncoding()
        }

        // LETTERS
        let (straining, where_, slammed) = m.strainAt(t)
        m.lastStrain = straining
        m.lastSlam = slammed
        var glitch: Double = t < m.glitchUntil && t >= m.wakeAt ? 1 : shocking ? max(0, 1 - shock * 3) : (m.born > 0 && m.born < 1 && rnd() < 0.12 ? 0.5 : 0)
        glitch = max(glitch, slammed * 0.9 * m.sleep, straining > 0.85 && rnd() < 0.25 ? 0.35 * m.sleep : 0)
        let scramble = max(m.born < 1 ? 0.1 + 0.45 * (1 - m.born) : 0, glitch * 0.6, m.blank * 0.3)
        let pointerNear = m.pointerSeen ? exp(-(now - m.pointerAt) / 2500) : 0
        var lu: [Float] = [
            Float(pxW), Float(pxH), Float(glyphs.width), Float(glyphs.height), Float(glyphs.count), Float(t), Float(glitch), Float(scramble),
            Float(m.restVmax), Float(m.restBeam), Float(m.cx), Float(m.cy),
            Float(m.pointerX / m.cell), Float(m.pointerY / m.cell), Float(pointerNear),
            Float(straining * m.sleep), Float(where_), Float(slammed * m.sleep), Float(m.cell * ratio), Float(m.sleep),
            Float(restGlyphs.width), Float(restGlyphs.height), Float(restGlyphs.count)
        ]
        // The characters, worked out once a cell: the eye's (not while it is fast asleep) and
        // the sleeping line's (only while it is there at all).
        for (on, pipe, tex) in [(awakeAtAll, gpu.cells, cellTex), (lineAtAll, gpu.restCells, restTex)] where on {
            let cp = MTLRenderPassDescriptor()
            cp.colorAttachments[0].texture = tex
            cp.colorAttachments[0].loadAction = rects == nil ? .dontCare : .load
            cp.colorAttachments[0].storeAction = .store
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: cp) else { continue }
            enc.setRenderPipelineState(pipe)
            enc.setFragmentBytes(&lu, length: lu.count * 4, index: 0)
            enc.setFragmentTexture(scene, index: 0)
            draw(enc, tex, rects: rects, margin: widen(tex) + 1)
            enc.endEncoding()
        }
        // The soft light (the half-size characters, their smaller copies and the light off them)
        // at most 30 times a second: it is soft, and a frame behind does not show.
        let lightNow = whole || CACurrentMediaTime() - lastLightAt > 1.0 / 31
        if lightNow { lastLightAt = CACurrentMediaTime() }
        // And at half size, for the light.
        let lp = MTLRenderPassDescriptor()
        lp.colorAttachments[0].texture = lettersTex
        lp.colorAttachments[0].loadAction = rects == nil ? .dontCare : .load
        lp.colorAttachments[0].storeAction = .store
        if lightNow, let enc = cmd.makeRenderCommandEncoder(descriptor: lp) {
            enc.setRenderPipelineState(gpu.letters)
            enc.setFragmentBytes(&lu, length: lu.count * 4, index: 0)
            enc.setFragmentTexture(cellTex, index: 0)
            enc.setFragmentTexture(glyphs.texture, index: 1)
            enc.setFragmentTexture(restGlyphs.texture, index: 2)
            enc.setFragmentTexture(restTex, index: 3)
            draw(enc, lettersTex, rects: rects, margin: widen(lettersTex))
            enc.endEncoding()
        }
        for level in 1..<max(1, lettersLevels.count) where lightNow {
            let dp = MTLRenderPassDescriptor()
            dp.colorAttachments[0].texture = lettersTex
            dp.colorAttachments[0].level = level
            dp.colorAttachments[0].loadAction = .dontCare
            dp.colorAttachments[0].storeAction = .store
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: dp) else { break }
            enc.setRenderPipelineState(gpu.down)
            enc.setFragmentTexture(lettersLevels[level - 1], index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }

        // The effects over it, on their grid of cells.
        let fxOn = m.effects.step()
        if fxOn {
            m.effects.bytes.withUnsafeBytes { raw in
                fxTex.replace(region: MTLRegionMake2D(0, 0, m.effects.cols, m.effects.rows), mipmapLevel: 0,
                              withBytes: raw.baseAddress!, bytesPerRow: m.effects.cols * 4)
            }
        }

        // What the page did to the eye's canvas: it starts out at the viewer as it wakes
        // (scale and brightness, 700ms), and jolts as it is slammed shut (steps, 260ms).
        var popScale = 1.0, bright = 1.0
        if m.popAt >= 0 {
            let k = (now - m.popAt) / 700
            if k >= 1 { m.popAt = -1 } else {
                let p = EyeView.bezier(0.2, 0.9, 0.3, 1, k)
                let keys: [(Double, Double, Double)] = [(0, 1, 1), (0.2, 1.12, 2.4), (0.55, 0.985, 1.1), (1, 1, 1)]
                for i in 0..<3 where p >= keys[i].0 && p <= keys[i + 1].0 {
                    let q = (p - keys[i].0) / (keys[i + 1].0 - keys[i].0)
                    popScale = keys[i].1 + (keys[i + 1].1 - keys[i].1) * q
                    bright = keys[i].2 + (keys[i + 1].2 - keys[i].2) * q
                }
            }
        }
        var jx = 0.0, jy = 0.0
        if m.joltAt >= 0 {
            let k = (now - m.joltAt) / 260
            if k >= 1 { m.joltAt = -1 } else {
                let p = floor(k * 5) / 5
                let keys: [(Double, Double, Double)] = [(0, 0, 0), (0.2, -0.5, 0.35), (0.45, 0.4, -0.25), (0.7, -0.15, 0.1), (1, 0, 0)]
                for i in 0..<4 where p >= keys[i].0 && p <= keys[i + 1].0 {
                    let q = (p - keys[i].0) / (keys[i + 1].0 - keys[i].0)
                    let vmin = min(m.width, m.height) / 100 * ratio
                    jx = (keys[i].1 + (keys[i + 1].1 - keys[i].1) * q) * vmin
                    jy = (keys[i].2 + (keys[i + 1].2 - keys[i].2) * q) * vmin
                }
            }
        }

        // SCREEN
        var su: [Float] = [
            Float(pxW), Float(pxH), Float((m.cx + lookX) / Double(m.cols)), Float(1 - (m.cy + lookY) / Double(m.rows)),
            Float(t), Float(m.tall), Float(m.followAmount), Float(m.born), Float(48 * ratio), Float(m.sleep), Float(m.blank),
            Float(log2(m.coarse * ratio)),
            Float(popScale), Float(m.popOrigin.x * ratio), Float(m.popOrigin.y * ratio), Float(bright), Float(jx), Float(jy),
            fxOn ? 1 : 0, Float(glyphs.width), Float(glyphs.height), Float(glyphs.count), Float(rnd() * 100),
            Float(lightTex.width), Float(lightTex.height)
        ]
        let qp = MTLRenderPassDescriptor()
        qp.colorAttachments[0].texture = lightTex
        qp.colorAttachments[0].loadAction = .dontCare
        qp.colorAttachments[0].storeAction = .store
        if lightNow, let enc = cmd.makeRenderCommandEncoder(descriptor: qp) {
            enc.setRenderPipelineState(gpu.light)
            enc.setFragmentBytes(&su, length: su.count * 4, index: 0)
            enc.setFragmentTexture(lettersTex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        var drawable: CAMetalDrawable?
        let out: MTLTexture
        if let target { out = target } else {
            guard let d = metal.nextDrawable() else { cmd.commit(); return false }
            drawable = d
            out = d.texture
        }
        let sp = MTLRenderPassDescriptor()
        sp.colorAttachments[0].texture = out
        // Drawing only parts, the rest keeps what it had: hidden behind windows, and drawn
        // whole again within half a second.
        sp.colorAttachments[0].loadAction = rects == nil ? .dontCare : .load
        sp.colorAttachments[0].storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: sp) {
            enc.setRenderPipelineState(gpu.screen)
            enc.setFragmentBytes(&su, length: su.count * 4, index: 0)
            enc.setFragmentTexture(lettersTex, index: 0)
            enc.setFragmentTexture(fxTex, index: 1)
            enc.setFragmentTexture(glyphs.texture, index: 2)
            enc.setFragmentTexture(lightTex, index: 3)
            enc.setFragmentBytes(&lu, length: lu.count * 4, index: 1)
            enc.setFragmentTexture(cellTex, index: 4)
            enc.setFragmentTexture(restGlyphs.texture, index: 5)
            enc.setFragmentTexture(restTex, index: 6)
            draw(enc, out, rects: rects, margin: 0)
            enc.endEncoding()
        }
        if let drawable { cmd.present(drawable) }
        cmd.addCompletedHandler { [weak self] done in
            let ms = (done.gpuEndTime - done.gpuStartTime) * 1000
            DispatchQueue.main.async {
                self?.gpuMs = ms
                self?.gpuTotalMs += ms
                self?.framesDrawn += 1
            }
        }
        cmd.commit()
        if target != nil { cmd.waitUntilCompleted() }
        return true
    }

    /// Draws a pass's full-screen triangle over only the parts of its target that are wanted:
    /// `rects` (fractions of the screen) widened by `margin` of the target's pixels, or all of
    /// it when `rects` is nil.
    private func draw(_ enc: MTLRenderCommandEncoder, _ target: MTLTexture, rects: [CGRect]?, margin: Double) {
        guard let rects else {
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            return
        }
        let w = Double(target.width), h = Double(target.height)
        for r in rects {
            let x0 = max(0, Int(floor(r.minX * w - margin))), y0 = max(0, Int(floor(r.minY * h - margin)))
            let x1 = min(target.width, Int(ceil(r.maxX * w + margin))), y1 = min(target.height, Int(ceil(r.maxY * h + margin)))
            guard x1 > x0, y1 > y0 else { continue }
            enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    /// The frame as it is now, as a picture (the lock screen's still).
    func snapshot() -> CGImage? {
        if scene == nil { rebuild() }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pxW, height: pxH, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let tex = gpu.device.makeTexture(descriptor: d), drawFrame(into: tex) else { return nil }
        var bytes = [UInt8](repeating: 0, count: pxW * pxH * 4)
        tex.getBytes(&bytes, bytesPerRow: pxW * 4, from: MTLRegionMake2D(0, 0, pxW, pxH), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: pxW, height: pxH, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pxW * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// CSS's cubic-bezier(x1, y1, x2, y2) at progress x.
    static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double) -> Double {
        let cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx
        let cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by
        var s = x
        for _ in 0..<8 {
            let fx = ((ax * s + bx) * s + cx) * s - x
            let d = (3 * ax * s + 2 * bx) * s + cx
            if abs(d) < 1e-6 { break }
            s -= fx / d
        }
        s = clamp(s, 0, 1)
        return ((ay * s + by) * s + cy) * s
    }
}
