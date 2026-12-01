import CoreGraphics
import Foundation

/// Santa, his sleigh and reindeer flying across the back of the room every now and again,
/// along a gentle S-curve, trailing sparkles.
///
/// The artwork is drawn once (procedurally, with Core Graphics) into sprites. Each frame the
/// sleigh and every reindeer are placed at their own point along the curve, so the team bends
/// round it like a train rather than sliding as one rigid picture.
final class SantaSleigh {
    struct Sparkle {
        var x: Float, y: Float, vx: Float, vy: Float   // output pixels, y down; px/s
        var life: Float, maxLife: Float, size: Float, phase: Float
        var color: Int
    }

    let size: CGSize
    private(set) var flying = false
    private var sparkles: [Sparkle] = []
    private var rng = XorShift(state: 0x5A17_A5EE_D5EE_D123)
    private var clock: Float = 0
    private var progress: Float = 0
    private var duration: Float = 9
    private var nextFlight: Float = 20
    private var pendingLaunch = false

    // Current flight.
    private var p0 = CGPoint.zero, p1 = CGPoint.zero, p2 = CGPoint.zero, p3 = CGPoint.zero
    private var pathLength: CGFloat = 1
    private var scale: CGFloat = 1
    private var reindeerCount = 4
    private var rudolph = true

    // Artwork (drawn at 2× for crisp downscaling).
    private let sleighSprite: CGImage
    private let reindeerFrames: [CGImage]
    private let rudolphFrames: [CGImage]
    private let starSprites: [CGImage]
    private let glowSprites: [CGImage]
    static let sleighCanvas = CGSize(width: 380, height: 260)
    static let reindeerCanvas = CGSize(width: 220, height: 175)
    private let art: CGContext
    private let glow: CGContext

    // Sparkle palette: gold, white, icy blue, rose.
    private static let sparkleColors: [(CGFloat, CGFloat, CGFloat)] = [(1, 0.82, 0.38), (1, 1, 1), (0.6, 0.85, 1), (1, 0.6, 0.75)]

    init(size: CGSize) {
        self.size = size
        func context() -> CGContext {
            CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        art = context()
        glow = context()
        art.interpolationQuality = .high
        art.setLineCap(.round)
        sleighSprite = SleighArt.sleigh()
        reindeerFrames = (0..<4).map { SleighArt.reindeer(frame: $0, rudolph: false) }
        rudolphFrames = (0..<4).map { SleighArt.reindeer(frame: $0, rudolph: true) }
        starSprites = Self.sparkleColors.map { SleighArt.star(color: $0) }
        glowSprites = [SleighArt.glow(color: (1, 0.75, 0.35)), SleighArt.glow(color: (1, 0.08, 0.05))]
    }

    func launchNow() { pendingLaunch = true }

    // MARK: Simulation

    func step(params: SnowParams, dt: Float) {
        clock += dt
        if !flying {
            if params.sleighEnabled { nextFlight -= dt }
            if pendingLaunch || (params.sleighEnabled && nextFlight <= 0) { start(params) }
        }
        pendingLaunch = false

        if flying {
            progress += dt / duration
            if progress >= 1 {
                flying = false
                let interval = 300 - 270 * params.sleighFrequency          // ~5 min … ~30 s
                nextFlight = interval * rng.range(0.6, 1.4)
            } else {
                emitSparkles(params: params, dt: dt)
            }
        }

        // Sparkles drift back, slow down, sink and fade.
        var i = 0
        while i < sparkles.count {
            var s = sparkles[i]
            s.life -= dt
            if s.life <= 0 {
                sparkles[i] = sparkles[sparkles.count - 1]
                sparkles.removeLast()
                continue
            }
            let drag = max(0, 1 - 0.9 * dt)
            s.vx *= drag
            s.vy = s.vy * drag + 22 * dt
            s.x += (s.vx + sinf(clock * 2.3 + s.phase) * 6) * dt
            s.y += s.vy * dt
            sparkles[i] = s
            i += 1
        }
    }

    private func start(_ params: SnowParams) {
        let W = size.width, H = size.height
        scale = (0.1 + 0.14 * CGFloat(params.sleighSize)) * W / Self.sleighCanvas.width
        reindeerCount = max(0, min(8, params.reindeerCount))
        rudolph = params.rudolph
        let teamAhead = teamLength()
        let sleighHalf = Self.sleighCanvas.width * scale / 2
        let margin = 0.04 * W

        let leftToRight = rng.bool()
        let y0 = CGFloat(rng.range(0.13, 0.33)) * H
        let y3 = y0 + CGFloat(rng.range(-0.08, 0.08)) * H
        // Start with the whole team off-screen, finish with the sleigh off the other side.
        var x0 = -(teamAhead + sleighHalf + margin)
        var x3 = W + sleighHalf + margin
        if !leftToRight { (x0, x3) = (W - x0, W - x3) }
        let rise = CGFloat(rng.range(0.05, 0.14)) * H, dip = CGFloat(rng.range(0.02, 0.12)) * H
        p0 = CGPoint(x: x0, y: y0)
        p1 = CGPoint(x: x0 + (x3 - x0) * 0.33, y: y0 - rise)
        p2 = CGPoint(x: x0 + (x3 - x0) * 0.66, y: y3 + dip)
        p3 = CGPoint(x: x3, y: y3)
        // Approximate the curve length for spacing the team along it.
        var length: CGFloat = 0
        var prev = p0
        for k in 1...40 {
            let q = bezier(CGFloat(k) / 40)
            length += hypot(q.x - prev.x, q.y - prev.y)
            prev = q
        }
        pathLength = length
        duration = 14 - 8 * params.sleighSpeed
        progress = 0
        flying = true
    }

    /// Distance from the sleigh's centre to the lead reindeer's centre.
    private func teamLength() -> CGFloat {
        let rows = (reindeerCount + 1) / 2 + (rudolph ? 1 : 0)
        guard rows > 0 else { return 0 }
        return Self.sleighCanvas.width * scale * 0.55 + CGFloat(rows) * spacing()
    }

    private func spacing() -> CGFloat { Self.reindeerCanvas.width * scale * 0.72 }

    private func bezier(_ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y)
    }

    private func tangent(_ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let x = 3 * u * u * (p1.x - p0.x) + 6 * u * t * (p2.x - p1.x) + 3 * t * t * (p3.x - p2.x)
        let y = 3 * u * u * (p1.y - p0.y) + 6 * u * t * (p2.y - p1.y) + 3 * t * t * (p3.y - p2.y)
        let l = max(hypot(x, y), 0.001)
        return CGPoint(x: x / l, y: y / l)
    }

    /// A point `ahead` pixels further along the curve than progress `t` (extrapolated past the end).
    private func pose(at t: CGFloat, ahead: CGFloat, bobPhase: Float) -> (CGPoint, CGPoint) {
        var tt = t + ahead / pathLength
        var extra: CGFloat = 0
        if tt > 1 { extra = (tt - 1) * pathLength; tt = 1 }
        if tt < 0 { extra = tt * pathLength; tt = 0 }
        let dir = tangent(tt)
        var p = bezier(tt)
        p.x += dir.x * extra
        p.y += dir.y * extra
        p.y += CGFloat(sinf(clock * 3.1 + bobPhase)) * 4 * scale / 0.6
        return (p, dir)
    }

    private func emitSparkles(params: SnowParams, dt: Float) {
        let (center, dir) = pose(at: CGFloat(progress), ahead: 0, bobPhase: 0)
        let rate = params.sleighSparkle * 400
        var count = Int(rate * dt)
        if rng.float() < rate * dt - Float(count) { count += 1 }
        let back = Self.sleighCanvas.width * scale * 0.42
        for _ in 0..<count {
            // From the back of the sleigh and along the runners.
            let along = back + CGFloat(rng.range(-10, 25)) * scale
            let drop = CGFloat(rng.range(-25, 35)) * scale
            let x = center.x - dir.x * along - dir.y * drop
            let y = center.y - dir.y * along + dir.x * drop
            let speed = rng.range(15, 70)
            let r = rng.float()
            let color = r < 0.5 ? 0 : r < 0.8 ? 1 : r < 0.95 ? 2 : 3
            let dust = rng.float() < 0.6
            sparkles.append(Sparkle(x: Float(x), y: Float(y),
                                    vx: -Float(dir.x) * speed + rng.range(-18, 18),
                                    vy: -Float(dir.y) * speed + rng.range(-12, 22),
                                    life: 0, maxLife: rng.range(1.5, 4.0),
                                    size: (dust ? rng.range(2.5, 5.5) : rng.range(8, 17)) * Float(scale / 0.45),
                                    phase: rng.range(0, 6.28), color: color))
            sparkles[sparkles.count - 1].life = sparkles[sparkles.count - 1].maxLife
        }
        if sparkles.count > 2200 { sparkles.removeFirst(sparkles.count - 2200) }
    }

    // MARK: Drawing

    var isVisible: Bool { flying || !sparkles.isEmpty }

    /// Returns (artwork, glowing bits). Both nil when nothing is on screen.
    func draw() -> (CGImage?, CGImage?) {
        guard isVisible else { return (nil, nil) }
        let H = size.height
        art.clear(CGRect(origin: .zero, size: size))
        glow.clear(CGRect(origin: .zero, size: size))

        if flying {
            let t = CGFloat(progress)
            let (sleighPos, sleighDir) = pose(at: t, ahead: 0, bobPhase: 0)

            // Team layout: pairs of reindeer (near + far), optional Rudolph alone at the front.
            struct Member { var ahead: CGFloat; var side: CGFloat; var far: Bool; var rudolph: Bool; var index: Int }
            var team: [Member] = []
            let first = Self.sleighCanvas.width * scale * 0.55 + spacing() * 0.5
            for i in 0..<reindeerCount {
                let row = i / 2
                let far = i % 2 == 1
                team.append(Member(ahead: first + CGFloat(row) * spacing(), side: far ? 14 * scale / 0.45 : 0,
                                   far: far, rudolph: false, index: i))
            }
            if rudolph {
                let rows = (reindeerCount + 1) / 2
                team.append(Member(ahead: first + CGFloat(rows) * spacing(), side: 6 * scale / 0.45, far: false,
                                   rudolph: true, index: reindeerCount))
            }

            let hand = place(CGPoint(x: 236, y: 158), canvas: Self.sleighCanvas, at: sleighPos, dir: sleighDir, s: 1, H: H)

            // Reins first (behind everything), then far reindeer, sleigh, near reindeer.
            art.setStrokeColor(CGColor(red: 0.28, green: 0.16, blue: 0.08, alpha: 0.85))
            art.setLineWidth(max(1, 1.6 * scale / 0.45))
            for m in team {
                let (p, d) = pose(at: t, ahead: m.ahead, bobPhase: Float(m.index) * 0.9 + 0.7)
                let pos = CGPoint(x: p.x - d.y * m.side, y: p.y + d.x * m.side)
                let harness = place(CGPoint(x: 124, y: 98), canvas: Self.reindeerCanvas, at: pos, dir: d, s: m.far ? 0.92 : 1, H: H)
                let mid = CGPoint(x: (hand.x + harness.x) / 2, y: (hand.y + harness.y) / 2 - 6 * scale)
                art.beginPath()
                art.move(to: hand)
                art.addQuadCurve(to: harness, control: mid)
                art.strokePath()
            }

            func drawMember(_ m: Member) {
                let (p, d) = pose(at: t, ahead: m.ahead, bobPhase: Float(m.index) * 0.9 + 0.7)
                let pos = CGPoint(x: p.x - d.y * m.side, y: p.y + d.x * m.side)
                let frame = (Int(clock * 9) + m.index * 2) % 4
                let sprite = m.rudolph ? rudolphFrames[frame] : reindeerFrames[frame]
                drawSprite(sprite, canvas: Self.reindeerCanvas, at: pos, dir: d, s: m.far ? 0.92 : 1,
                           alpha: m.far ? 0.82 : 1, H: H)
                if m.rudolph {
                    let nose = place(CGPoint(x: 206, y: 124), canvas: Self.reindeerCanvas, at: pos, dir: d, s: 1, H: H)
                    let pulse = 0.75 + 0.25 * CGFloat(sinf(clock * 5))
                    let g = 46 * scale / 0.45 * pulse
                    glow.setAlpha(0.9)
                    glow.draw(glowSprites[1], in: CGRect(x: nose.x - g / 2, y: nose.y - g / 2, width: g, height: g))
                    glow.setAlpha(1)
                }
            }
            team.filter(\.far).forEach(drawMember)
            drawSprite(sleighSprite, canvas: Self.sleighCanvas, at: sleighPos, dir: sleighDir, s: 1, alpha: 1, H: H)
            team.filter { !$0.far }.forEach(drawMember)

            // Lantern on the front of the sleigh.
            let lantern = place(CGPoint(x: 312, y: 150), canvas: Self.sleighCanvas, at: sleighPos, dir: sleighDir, s: 1, H: H)
            let g = 70 * scale / 0.45 * (0.9 + 0.1 * CGFloat(sinf(clock * 7)))
            glow.setAlpha(0.8)
            glow.draw(glowSprites[0], in: CGRect(x: lantern.x - g / 2, y: lantern.y - g / 2, width: g, height: g))
            glow.setAlpha(1)
        }

        // Sparkles.
        for s in sparkles {
            let f = s.life / s.maxLife
            let twinkle = 0.55 + 0.45 * sinf(clock * 13 + s.phase)
            let alpha = CGFloat(powf(f, 0.7) * twinkle)
            let d = CGFloat(s.size * (0.45 + 0.55 * f))
            glow.setAlpha(alpha)
            glow.draw(starSprites[s.color], in: CGRect(x: CGFloat(s.x) - d / 2, y: H - CGFloat(s.y) - d / 2, width: d, height: d))
        }
        glow.setAlpha(1)
        return (art.makeImage(), glow.makeImage())
    }

    /// Converts a point in a sprite's canvas (y up) to output CG coordinates for a sprite centred at `at`.
    private func place(_ local: CGPoint, canvas: CGSize, at: CGPoint, dir: CGPoint, s: CGFloat, H: CGFloat) -> CGPoint {
        let (angle, flip) = orientation(dir)
        var v = CGPoint(x: (local.x - canvas.width / 2) * scale * s, y: (local.y - canvas.height / 2) * scale * s)
        if flip { v.y = -v.y }
        let c = cos(angle), sn = sin(angle)
        return CGPoint(x: at.x + v.x * c - v.y * sn, y: (H - at.y) + v.x * sn + v.y * c)
    }

    private func orientation(_ dir: CGPoint) -> (CGFloat, Bool) {
        // dir is in y-down output space; CG is y-up.
        let angle = atan2(-dir.y, dir.x)
        return (angle, dir.x < 0)
    }

    private func drawSprite(_ image: CGImage, canvas: CGSize, at: CGPoint, dir: CGPoint, s: CGFloat, alpha: CGFloat, H: CGFloat) {
        let (angle, flip) = orientation(dir)
        art.saveGState()
        art.translateBy(x: at.x, y: H - at.y)
        art.rotate(by: angle)
        if flip { art.scaleBy(x: 1, y: -1) }
        art.scaleBy(x: scale * s, y: scale * s)
        art.setAlpha(alpha)
        art.draw(image, in: CGRect(x: -canvas.width / 2, y: -canvas.height / 2, width: canvas.width, height: canvas.height))
        art.restoreGState()
    }
}

// MARK: - Artwork

/// Procedural Core Graphics artwork. All coordinates are in each sprite's canvas, y up, facing right.
enum SleighArt {
    private static let renderScale: CGFloat = 2
    private static let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func canvas(_ size: CGSize, draw: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: Int(size.width * renderScale), height: Int(size.height * renderScale),
                            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: renderScale, y: renderScale)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        draw(ctx)
        return ctx.makeImage()!
    }

    private static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: cs, components: [r, g, b, a])!
    }

    private static func fillGradient(_ ctx: CGContext, _ path: CGPath, top: CGColor, bottom: CGColor) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let box = path.boundingBox
        let gradient = CGGradient(colorsSpace: cs, colors: [bottom, top] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: box.midX, y: box.minY), end: CGPoint(x: box.midX, y: box.maxY), options: [])
        ctx.restoreGState()
    }

    private static func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry), transform: nil)
    }

    static let gold = (CGFloat(0.95), CGFloat(0.74), CGFloat(0.25))

    // MARK: Sleigh + Santa

    static func sleigh() -> CGImage {
        canvas(SantaSleigh.sleighCanvas) { ctx in
            let goldC = color(gold.0, gold.1, gold.2)
            let goldLight = color(1, 0.93, 0.62)

            // Runners and struts.
            let runner = CGMutablePath()
            runner.move(to: CGPoint(x: 28, y: 58))
            runner.addQuadCurve(to: CGPoint(x: 48, y: 40), control: CGPoint(x: 30, y: 40))
            runner.addLine(to: CGPoint(x: 300, y: 40))
            runner.addCurve(to: CGPoint(x: 348, y: 96), control1: CGPoint(x: 330, y: 40), control2: CGPoint(x: 352, y: 62))
            runner.addCurve(to: CGPoint(x: 322, y: 94), control1: CGPoint(x: 344, y: 118), control2: CGPoint(x: 318, y: 112))
            ctx.setStrokeColor(color(0.62, 0.44, 0.1))
            ctx.setLineWidth(8)
            ctx.addPath(runner); ctx.strokePath()
            ctx.setStrokeColor(goldC)
            ctx.setLineWidth(5.5)
            ctx.addPath(runner); ctx.strokePath()
            ctx.setStrokeColor(goldLight)
            ctx.setLineWidth(1.6)
            ctx.saveGState(); ctx.translateBy(x: 0, y: 1.5); ctx.addPath(runner); ctx.strokePath(); ctx.restoreGState()
            ctx.setStrokeColor(goldC)
            ctx.setLineWidth(5)
            for (a, b) in [((85.0, 40.0), (88.0, 76.0)), ((175.0, 40.0), (175.0, 76.0)), ((262.0, 40.0), (258.0, 78.0))] {
                ctx.move(to: CGPoint(x: a.0, y: a.1)); ctx.addLine(to: CGPoint(x: b.0, y: b.1))
            }
            ctx.strokePath()

            // Sack of presents at the back.
            let sack = ellipse(72, 168, 34, 40)
            fillGradient(ctx, sack, top: color(0.68, 0.48, 0.28), bottom: color(0.42, 0.27, 0.14))
            for (x, y, w, h, box, ribbon) in [
                (46.0, 190.0, 24.0, 22.0, (0.1, 0.55, 0.25), (0.9, 0.15, 0.15)),
                (76.0, 200.0, 20.0, 18.0, (0.15, 0.35, 0.85), (0.98, 0.8, 0.3)),
                (62.0, 210.0, 16.0, 15.0, (0.85, 0.2, 0.55), (1.0, 1.0, 1.0)),
            ] {
                let r = CGRect(x: x, y: y, width: w, height: h)
                ctx.setFillColor(color(box.0, box.1, box.2)); ctx.fill(r)
                ctx.setFillColor(color(ribbon.0, ribbon.1, ribbon.2))
                ctx.fill(CGRect(x: r.midX - 2, y: r.minY, width: 4, height: r.height))
                ctx.fill(CGRect(x: r.minX, y: r.midY - 2, width: r.width, height: 4))
                ctx.fillEllipse(in: CGRect(x: r.midX - 5, y: r.maxY - 2, width: 5, height: 5))
                ctx.fillEllipse(in: CGRect(x: r.midX, y: r.maxY - 2, width: 5, height: 5))
            }

            // Santa: coat.
            let coat = ellipse(140, 152, 46, 46)
            fillGradient(ctx, coat, top: color(0.9, 0.1, 0.12), bottom: color(0.5, 0.03, 0.05))
            ctx.saveGState()
            ctx.addPath(coat); ctx.clip()
            ctx.setFillColor(color(0.98, 0.98, 0.96))
            ctx.fill(CGRect(x: 168, y: 100, width: 16, height: 110))          // fur down the front
            ctx.setFillColor(color(0.1, 0.08, 0.08))
            ctx.fill(CGRect(x: 90, y: 136, width: 100, height: 13))            // belt
            ctx.restoreGState()
            ctx.setStrokeColor(goldC); ctx.setLineWidth(2.5)
            ctx.stroke(CGRect(x: 160, y: 134, width: 14, height: 17))          // buckle

            // Head.
            ctx.setFillColor(color(0.98, 0.8, 0.68))
            ctx.fillEllipse(in: CGRect(x: 132, y: 190, width: 40, height: 40))
            ctx.setFillColor(color(0.98, 0.55, 0.55, 0.55))
            ctx.fillEllipse(in: CGRect(x: 158, y: 199, width: 12, height: 10))  // rosy cheek
            // Beard and moustache.
            let beard = CGMutablePath()
            for (x, y, r) in [(150.0, 192.0, 18.0), (163.0, 188.0, 13.0), (138.0, 189.0, 14.0), (151.0, 177.0, 15.0), (162.0, 174.0, 10.0)] {
                beard.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            }
            fillGradient(ctx, beard, top: color(1, 1, 1), bottom: color(0.82, 0.85, 0.9))
            ctx.setFillColor(color(0.97, 0.97, 0.98))
            ctx.fillEllipse(in: CGRect(x: 158, y: 198, width: 18, height: 9))
            ctx.setFillColor(color(0.95, 0.62, 0.55))
            ctx.fillEllipse(in: CGRect(x: 170, y: 204, width: 10, height: 9))   // nose
            ctx.setFillColor(color(0.12, 0.1, 0.1))
            ctx.fillEllipse(in: CGRect(x: 162, y: 213, width: 4.5, height: 5))  // eye
            ctx.setFillColor(color(1, 1, 1))
            ctx.fillEllipse(in: CGRect(x: 163.5, y: 215.5, width: 1.6, height: 1.6))

            // Hat, flopping back, with brim and pom-pom.
            let hat = CGMutablePath()
            hat.move(to: CGPoint(x: 130, y: 224))
            hat.addCurve(to: CGPoint(x: 140, y: 254), control1: CGPoint(x: 132, y: 240), control2: CGPoint(x: 134, y: 250))
            hat.addCurve(to: CGPoint(x: 100, y: 236), control1: CGPoint(x: 120, y: 260), control2: CGPoint(x: 104, y: 252))
            hat.addCurve(to: CGPoint(x: 122, y: 232), control1: CGPoint(x: 108, y: 238), control2: CGPoint(x: 116, y: 236))
            hat.addCurve(to: CGPoint(x: 176, y: 226), control1: CGPoint(x: 150, y: 248), control2: CGPoint(x: 172, y: 242))
            hat.closeSubpath()
            fillGradient(ctx, hat, top: color(0.92, 0.12, 0.14), bottom: color(0.6, 0.04, 0.06))
            let brim = CGPath(roundedRect: CGRect(x: 126, y: 218, width: 54, height: 13), cornerWidth: 6.5, cornerHeight: 6.5, transform: nil)
            fillGradient(ctx, brim, top: color(1, 1, 1), bottom: color(0.84, 0.86, 0.9))
            fillGradient(ctx, ellipse(100, 234, 9, 9), top: color(1, 1, 1), bottom: color(0.84, 0.86, 0.9))

            // Sleigh body (covers Santa's lap).
            let body = CGMutablePath()
            body.move(to: CGPoint(x: 30, y: 152))
            body.addCurve(to: CGPoint(x: 48, y: 74), control1: CGPoint(x: 16, y: 122), control2: CGPoint(x: 24, y: 82))
            body.addLine(to: CGPoint(x: 252, y: 74))
            body.addCurve(to: CGPoint(x: 308, y: 128), control1: CGPoint(x: 288, y: 74), control2: CGPoint(x: 308, y: 98))
            body.addCurve(to: CGPoint(x: 286, y: 154), control1: CGPoint(x: 308, y: 148), control2: CGPoint(x: 296, y: 156))
            body.addCurve(to: CGPoint(x: 276, y: 130), control1: CGPoint(x: 276, y: 152), control2: CGPoint(x: 272, y: 138))
            body.addCurve(to: CGPoint(x: 150, y: 122), control1: CGPoint(x: 240, y: 120), control2: CGPoint(x: 190, y: 118))
            body.addCurve(to: CGPoint(x: 30, y: 152), control1: CGPoint(x: 100, y: 124), control2: CGPoint(x: 52, y: 152))
            body.closeSubpath()
            fillGradient(ctx, body, top: color(0.92, 0.1, 0.13), bottom: color(0.42, 0.02, 0.05))
            // Gloss along the top.
            ctx.saveGState()
            ctx.addPath(body); ctx.clip()
            ctx.setStrokeColor(color(1, 1, 1, 0.28)); ctx.setLineWidth(5)
            ctx.move(to: CGPoint(x: 40, y: 140))
            ctx.addCurve(to: CGPoint(x: 270, y: 124), control1: CGPoint(x: 100, y: 116), control2: CGPoint(x: 200, y: 110))
            ctx.strokePath()
            ctx.restoreGState()
            // Gold trim and scrollwork.
            ctx.setStrokeColor(goldC); ctx.setLineWidth(3.5)
            ctx.addPath(body); ctx.strokePath()
            ctx.setLineWidth(2.2)
            let scroll = CGMutablePath()
            scroll.move(to: CGPoint(x: 62, y: 98))
            scroll.addCurve(to: CGPoint(x: 150, y: 96), control1: CGPoint(x: 90, y: 112), control2: CGPoint(x: 120, y: 84))
            scroll.addCurve(to: CGPoint(x: 246, y: 98), control1: CGPoint(x: 180, y: 110), control2: CGPoint(x: 214, y: 84))
            scroll.addArc(center: CGPoint(x: 252, y: 104), radius: 7, startAngle: .pi * 1.2, endAngle: .pi * 2.6, clockwise: false)
            ctx.addPath(scroll); ctx.strokePath()
            for x in stride(from: 90.0, through: 220.0, by: 65.0) {
                ctx.setFillColor(goldLight)
                ctx.fillEllipse(in: CGRect(x: x - 4, y: 100, width: 8, height: 8))
            }

            // Arm holding the reins, over the dash.
            ctx.setStrokeColor(color(0.8, 0.08, 0.1)); ctx.setLineWidth(17)
            ctx.move(to: CGPoint(x: 162, y: 172)); ctx.addQuadCurve(to: CGPoint(x: 226, y: 158), control: CGPoint(x: 196, y: 178))
            ctx.strokePath()
            ctx.setFillColor(color(0.98, 0.98, 0.96))
            ctx.fillEllipse(in: CGRect(x: 214, y: 150, width: 18, height: 18))  // cuff
            ctx.setFillColor(color(0.08, 0.3, 0.14))
            ctx.fillEllipse(in: CGRect(x: 228, y: 150, width: 17, height: 16))  // mitten

            // Lantern on the front.
            ctx.setStrokeColor(goldC); ctx.setLineWidth(2)
            ctx.move(to: CGPoint(x: 302, y: 140)); ctx.addLine(to: CGPoint(x: 312, y: 160)); ctx.strokePath()
            ctx.setFillColor(color(1, 0.86, 0.5))
            ctx.fill(CGRect(x: 306, y: 142, width: 12, height: 15))
            ctx.setStrokeColor(color(0.55, 0.38, 0.1)); ctx.setLineWidth(1.5)
            ctx.stroke(CGRect(x: 306, y: 142, width: 12, height: 15))
        }
    }

    // MARK: Reindeer

    static func reindeer(frame: Int, rudolph: Bool) -> CGImage {
        canvas(SantaSleigh.reindeerCanvas) { ctx in
            let fur = color(0.6, 0.4, 0.23), furDark = color(0.4, 0.25, 0.13), belly = color(0.82, 0.66, 0.48)
            let hoof = color(0.16, 0.12, 0.1)
            // Gallop poses (degrees from vertical, + = forward) for front and back legs.
            let poses: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(62, -55, -45, 30), (30, -22, -70, 55), (-12, 18, -35, 70), (30, -22, -70, 55)]
            let (front, back, frontBend, backBend) = poses[frame % 4]

            func leg(root: CGPoint, angle: CGFloat, bend: CGFloat, color legColor: CGColor, width: CGFloat) {
                let a = angle * .pi / 180, b = (angle + bend) * .pi / 180
                let knee = CGPoint(x: root.x + 24 * sin(a), y: root.y - 24 * cos(a))
                let foot = CGPoint(x: knee.x + 24 * sin(b), y: knee.y - 24 * cos(b))
                ctx.setStrokeColor(legColor); ctx.setLineWidth(width)
                ctx.move(to: root); ctx.addLine(to: knee); ctx.addLine(to: foot); ctx.strokePath()
                ctx.setFillColor(hoof)
                ctx.fillEllipse(in: CGRect(x: foot.x - 4, y: foot.y - 3.5, width: 8, height: 6))
            }
            // Far legs (darker, behind the body).
            leg(root: CGPoint(x: 140, y: 80), angle: front - 12, bend: frontBend, color: furDark, width: 6)
            leg(root: CGPoint(x: 72, y: 82), angle: back + 10, bend: backBend, color: furDark, width: 7)

            // Tail.
            ctx.setFillColor(color(0.97, 0.95, 0.92))
            ctx.fillEllipse(in: CGRect(x: 40, y: 92, width: 16, height: 11))

            // Body.
            let body = ellipse(104, 92, 58, 25)
            fillGradient(ctx, body, top: fur, bottom: belly)
            // Neck.
            let neck = CGMutablePath()
            neck.move(to: CGPoint(x: 138, y: 106))
            neck.addCurve(to: CGPoint(x: 170, y: 138), control1: CGPoint(x: 150, y: 126), control2: CGPoint(x: 158, y: 136))
            neck.addLine(to: CGPoint(x: 184, y: 128))
            neck.addCurve(to: CGPoint(x: 156, y: 84), control1: CGPoint(x: 172, y: 108), control2: CGPoint(x: 168, y: 92))
            neck.closeSubpath()
            fillGradient(ctx, neck, top: fur, bottom: belly)

            // Antlers.
            for (dx, shade) in [(CGFloat(7), CGFloat(0.78)), (CGFloat(0), CGFloat(0.9))] {
                ctx.setStrokeColor(color(0.9 * shade, 0.8 * shade, 0.6 * shade)); ctx.setLineWidth(3.6)
                ctx.move(to: CGPoint(x: 172 + dx, y: 142))
                ctx.addCurve(to: CGPoint(x: 150 + dx, y: 172), control1: CGPoint(x: 168 + dx, y: 158), control2: CGPoint(x: 160 + dx, y: 168))
                ctx.move(to: CGPoint(x: 168 + dx, y: 156)); ctx.addLine(to: CGPoint(x: 178 + dx, y: 168))
                ctx.move(to: CGPoint(x: 160 + dx, y: 165)); ctx.addLine(to: CGPoint(x: 164 + dx, y: 174))
                ctx.move(to: CGPoint(x: 164 + dx, y: 150)); ctx.addLine(to: CGPoint(x: 154 + dx, y: 156))
                ctx.strokePath()
            }

            // Head.
            ctx.saveGState()
            ctx.translateBy(x: 182, y: 132); ctx.rotate(by: -0.38)
            fillGradient(ctx, ellipse(0, 0, 19, 12.5), top: fur, bottom: furDark)
            ctx.restoreGState()
            fillGradient(ctx, ellipse(198, 124, 11, 7.5), top: belly, bottom: fur)          // snout
            // Ear.
            ctx.setFillColor(furDark)
            let ear = CGMutablePath()
            ear.move(to: CGPoint(x: 172, y: 140)); ear.addQuadCurve(to: CGPoint(x: 156, y: 146), control: CGPoint(x: 160, y: 136))
            ear.addQuadCurve(to: CGPoint(x: 172, y: 140), control: CGPoint(x: 166, y: 150))
            ctx.addPath(ear); ctx.fillPath()
            // Eye.
            ctx.setFillColor(color(0.08, 0.06, 0.05))
            ctx.fillEllipse(in: CGRect(x: 182, y: 134, width: 5, height: 5))
            ctx.setFillColor(color(1, 1, 1))
            ctx.fillEllipse(in: CGRect(x: 184, y: 136.5, width: 1.6, height: 1.6))
            // Nose.
            if rudolph {
                fillGradient(ctx, ellipse(206, 124, 6.5, 6.5), top: color(1, 0.35, 0.3), bottom: color(0.8, 0.02, 0.02))
                ctx.setFillColor(color(1, 1, 1, 0.8))
                ctx.fillEllipse(in: CGRect(x: 204, y: 126, width: 3, height: 3))
            } else {
                ctx.setFillColor(color(0.15, 0.1, 0.08))
                ctx.fillEllipse(in: CGRect(x: 203, y: 121, width: 7, height: 6))
            }

            // Harness with bells.
            let strap = CGPath(roundedRect: CGRect(x: 118, y: 70, width: 10, height: 46), cornerWidth: 4, cornerHeight: 4, transform: nil)
            fillGradient(ctx, strap, top: color(0.85, 0.08, 0.1), bottom: color(0.55, 0.03, 0.05))
            ctx.setStrokeColor(color(0.85, 0.08, 0.1)); ctx.setLineWidth(5)
            ctx.move(to: CGPoint(x: 150, y: 104)); ctx.addLine(to: CGPoint(x: 166, y: 124)); ctx.strokePath()
            for (x, y) in [(123.0, 70.0), (123.0, 82.0), (158.0, 112.0)] {
                fillGradient(ctx, ellipse(x, y, 4.2, 4.2), top: color(1, 0.92, 0.55), bottom: color(gold.0 * 0.8, gold.1 * 0.8, gold.2 * 0.8))
            }

            // Near legs (in front of the body).
            leg(root: CGPoint(x: 146, y: 78), angle: front, bend: frontBend, color: fur, width: 6.5)
            leg(root: CGPoint(x: 78, y: 80), angle: back, bend: backBend, color: fur, width: 7.5)
        }
    }

    // MARK: Sparkles and glows

    /// A four-pointed star with a soft halo.
    static func star(color c: (CGFloat, CGFloat, CGFloat)) -> CGImage {
        let n: CGFloat = 32
        return canvas(CGSize(width: n, height: n)) { ctx in
            let center = CGPoint(x: n / 2, y: n / 2)
            let halo = CGGradient(colorsSpace: cs, colors: [color(c.0, c.1, c.2, 0.55), color(c.0, c.1, c.2, 0)] as CFArray,
                                  locations: [0, 1])!
            ctx.drawRadialGradient(halo, startCenter: center, startRadius: 0, endCenter: center, endRadius: n / 2, options: [])
            func ray(_ length: CGFloat, _ width: CGFloat, _ angle: CGFloat) {
                ctx.saveGState()
                ctx.translateBy(x: center.x, y: center.y); ctx.rotate(by: angle)
                let p = CGMutablePath()
                p.move(to: CGPoint(x: 0, y: length)); p.addLine(to: CGPoint(x: width, y: 0))
                p.addLine(to: CGPoint(x: 0, y: -length)); p.addLine(to: CGPoint(x: -width, y: 0)); p.closeSubpath()
                ctx.addPath(p)
                ctx.setFillColor(color(min(1, c.0 + 0.3), min(1, c.1 + 0.3), min(1, c.2 + 0.3), 1))
                ctx.fillPath()
                ctx.restoreGState()
            }
            ray(n * 0.48, 1.6, 0); ray(n * 0.48, 1.6, .pi / 2)
            ray(n * 0.24, 1.1, .pi / 4); ray(n * 0.24, 1.1, -.pi / 4)
            ctx.setFillColor(color(1, 1, 1))
            ctx.fillEllipse(in: CGRect(x: center.x - 2.2, y: center.y - 2.2, width: 4.4, height: 4.4))
        }
    }

    static func glow(color c: (CGFloat, CGFloat, CGFloat)) -> CGImage {
        let n: CGFloat = 64
        return canvas(CGSize(width: n, height: n)) { ctx in
            let center = CGPoint(x: n / 2, y: n / 2)
            let g = CGGradient(colorsSpace: cs, colors: [color(1, 1, 1, 1), color(c.0, c.1, c.2, 0.85), color(c.0, c.1, c.2, 0)] as CFArray,
                               locations: [0, 0.15, 1])!
            ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: n / 2, options: [])
        }
    }
}
