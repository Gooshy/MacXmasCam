import CoreGraphics
import Foundation

enum LightPattern: String, Codable, CaseIterable, Identifiable {
    case show, twinkle, flash, chase, steady
    var id: String { rawValue }
    var label: String {
        switch self {
        case .show: "Light show (mix)"
        case .twinkle: "Twinkle"
        case .flash: "Flash"
        case .chase: "Chase"
        case .steady: "Steady"
        }
    }
}

enum LightColors: String, Codable, CaseIterable, Identifiable {
    case classic, warmWhite, candyCane, icy
    var id: String { rawValue }
    var label: String {
        switch self {
        case .classic: "Classic multicolour"
        case .warmWhite: "Warm white"
        case .candyCane: "Candy cane"
        case .icy: "Icy blue"
        }
    }
    var palette: [(CGFloat, CGFloat, CGFloat)] {
        switch self {
        case .classic: [(1, 0.12, 0.08), (0.1, 0.95, 0.25), (0.2, 0.45, 1), (1, 0.68, 0.08), (0.95, 0.2, 0.85)]
        case .warmWhite: [(1, 0.8, 0.5)]
        case .candyCane: [(1, 0.1, 0.1), (1, 0.96, 0.92)]
        case .icy: [(0.55, 0.85, 1), (1, 1, 1), (0.35, 0.55, 1)]
        }
    }
}

/// A string of lights the user placed. Points are normalised (0…1), origin top-left.
struct LightString: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case draped, wrapped, outline }
    var id = UUID()
    var kind: Kind
    var points: [CGPoint] = []
    var closed = false
    var wrapWidth: Float = 0.016     // half-thickness of the thing it's wrapped round, × frame width
}

enum OrnamentColor: String, Codable, CaseIterable, Identifiable {
    case red, gold, green, blue, silver, purple
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var rgb: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .red: (0.85, 0.06, 0.08)
        case .gold: (0.95, 0.72, 0.2)
        case .green: (0.05, 0.6, 0.2)
        case .blue: (0.12, 0.3, 0.9)
        case .silver: (0.78, 0.8, 0.85)
        case .purple: (0.55, 0.15, 0.75)
        }
    }
}

/// A bauble hanging on the wall. Position is where the ball sits (normalised, origin top-left).
struct Ornament: Codable, Equatable, Identifiable {
    var id = UUID()
    var position: CGPoint
    var color: OrnamentColor
    var size: Float = 0.018           // ball radius × frame width
}

/// Generates bulb/wire geometry for light strings and draws them each frame.
final class LightsRenderer {
    struct Bulb { var p: CGPoint; var index: Int; var back: Bool; var seed: Float }
    struct Wire { var points: [CGPoint]; var back: Bool }

    let size: CGSize
    private let context: CGContext
    private let ornamentContext: CGContext
    private var cachedStrings: [LightString] = []
    private var wires: [Wire] = []
    private var bulbs: [Bulb] = []
    private var sprites: [LightColors: [CGImage]] = [:]

    init(size: CGSize) {
        self.size = size
        context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ornamentContext = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                    bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setLineCap(.round)
        context.setLineJoin(.round)
    }

    // MARK: Layout (pixels, origin top-left)

    private func layout(_ strings: [LightString]) {
        guard strings != cachedStrings else { return }
        cachedStrings = strings
        wires = []
        bulbs = []
        var index = 0
        var seed: UInt64 = 7
        func nextSeed() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(seed >> 40) / Float(1 << 24)
        }

        for s in strings where s.points.count >= 2 {
            let pts = s.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            switch s.kind {
            case .draped:
                var path: [CGPoint] = []
                var segments = Array(zip(pts, pts.dropFirst()))
                if s.closed { segments.append((pts[pts.count - 1], pts[0])) }
                for (a, b) in segments {
                    let len = hypot(b.x - a.x, b.y - a.y)
                    let horizontal = abs(b.x - a.x) / max(len, 1)
                    let sag = len * (0.02 + 0.07 * horizontal)
                    let n = max(2, Int(len / 4))
                    for k in (path.isEmpty ? 0 : 1)...n {
                        let t = CGFloat(k) / CGFloat(n)
                        path.append(CGPoint(x: a.x + (b.x - a.x) * t,
                                            y: a.y + (b.y - a.y) * t + 4 * sag * t * (1 - t)))
                    }
                }
                wires.append(Wire(points: path, back: false))
                for p in resample(path, spacing: 26) {
                    bulbs.append(Bulb(p: CGPoint(x: p.x, y: p.y + 3), index: index, back: false, seed: nextSeed()))
                    index += 1
                }

            case .outline:
                let path = resample(pts + [pts[0]], spacing: 2)
                wires.append(Wire(points: path, back: false))
                for p in resample(path, spacing: 22) {
                    bulbs.append(Bulb(p: p, index: index, back: false, seed: nextSeed()))
                    index += 1
                }

            case .wrapped:
                let w = CGFloat(s.wrapWidth) * size.width
                let pitch = max(w * 2.6, 16)
                let spine = resample(pts, spacing: 2)
                var run: [CGPoint] = []
                var runBack = false
                var lastBulbAt: CGFloat = -.infinity
                for (k, p) in spine.enumerated() {
                    let distance = CGFloat(k) * 2
                    let q = spine[min(k + 1, spine.count - 1)], o = spine[max(k - 1, 0)]
                    let tl = max(hypot(q.x - o.x, q.y - o.y), 0.001)
                    let normal = CGPoint(x: -(q.y - o.y) / tl, y: (q.x - o.x) / tl)
                    let phase = 2 * CGFloat.pi * distance / pitch
                    let point = CGPoint(x: p.x + normal.x * w * sin(phase), y: p.y + normal.y * w * sin(phase))
                    let back = cos(phase) < 0
                    if back != runBack, !run.isEmpty {
                        wires.append(Wire(points: run + [point], back: runBack))
                        run = []
                    }
                    runBack = back
                    run.append(point)
                    if distance - lastBulbAt >= pitch / 3 {
                        lastBulbAt = distance
                        bulbs.append(Bulb(p: point, index: index, back: back, seed: nextSeed()))
                        index += 1
                    }
                }
                if run.count > 1 { wires.append(Wire(points: run, back: runBack)) }
            }
        }
    }

    private func resample(_ pts: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        guard var prev = pts.first else { return [] }
        var out = [prev]
        var carry: CGFloat = 0
        for p in pts.dropFirst() {
            var seg = hypot(p.x - prev.x, p.y - prev.y)
            var start = prev
            while carry + seg >= spacing {
                let t = (spacing - carry) / seg
                let q = CGPoint(x: start.x + (p.x - start.x) * t, y: start.y + (p.y - start.y) * t)
                out.append(q)
                seg -= spacing - carry
                start = q
                carry = 0
            }
            carry += seg
            prev = p
        }
        return out
    }

    // MARK: Animation

    private func level(_ b: Bulb, t: Float, pattern: LightPattern) -> Float {
        switch pattern {
        case .steady:
            return 1
        case .twinkle:
            let v = 0.5 + 0.5 * sinf(t * (1.2 + b.seed * 2.4) + b.seed * 40)
            let sparkle = (t * 0.6 + b.seed * 13).truncatingRemainder(dividingBy: 1) < 0.035
            return sparkle ? 1.15 : 0.3 + 0.7 * v * v
        case .flash:
            return (b.index + Int(t * 1.6)) % 2 == 0 ? 1 : 0.1
        case .chase:
            return ((Int(t * 7) - b.index) % 4 + 4) % 4 == 0 ? 1 : 0.22
        case .show:
            let phase = Int(t / 7) % 4
            return level(b, t: t, pattern: [.twinkle, .flash, .twinkle, .chase][phase])
        }
    }

    private func glowSprites(_ colors: LightColors) -> [CGImage] {
        if let cached = sprites[colors] { return cached }
        let made = colors.palette.map { c -> CGImage in
            let n = 64
            let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let gradient = CGGradient(colorsSpace: cs, colors: [
                CGColor(colorSpace: cs, components: [1, 1, 1, 1])!,
                CGColor(colorSpace: cs, components: [c.0, c.1, c.2, 0.9])!,
                CGColor(colorSpace: cs, components: [c.0, c.1, c.2, 0.25])!,
                CGColor(colorSpace: cs, components: [c.0, c.1, c.2, 0])!,
            ] as CFArray, locations: [0, 0.12, 0.4, 1])!
            let center = CGPoint(x: n / 2, y: n / 2)
            ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: CGFloat(n) / 2, options: [])
            return ctx.makeImage()!
        }
        sprites[colors] = made
        return made
    }

    /// Draws all strings and returns the image (Core Image orientation is handled by the caller via CGImage).
    func draw(_ strings: [LightString], time: Float, params: SnowParams) -> CGImage? {
        layout(strings)
        let ctx = context
        ctx.clear(CGRect(origin: .zero, size: size))
        guard !bulbs.isEmpty || !wires.isEmpty else { return nil }
        let palette = params.lightColors.palette
        let glows = glowSprites(params.lightColors)
        let H = size.height
        let brightness = CGFloat(params.lightBrightness)

        for back in [true, false] {
            // Wire.
            ctx.setStrokeColor(CGColor(red: 0.04, green: 0.12, blue: 0.05, alpha: back ? 0.55 : 0.95))
            ctx.setLineWidth(back ? 1.2 : 1.8)
            for wire in wires where wire.back == back {
                guard let first = wire.points.first else { continue }
                ctx.beginPath()
                ctx.move(to: CGPoint(x: first.x, y: H - first.y))
                for p in wire.points.dropFirst() { ctx.addLine(to: CGPoint(x: p.x, y: H - p.y)) }
                ctx.strokePath()
            }
            // Bulbs.
            for b in bulbs where b.back == back {
                let ci = b.index % palette.count
                let c = palette[ci]
                let l = CGFloat(max(0, level(b, t: time, pattern: params.lightPattern))) * (back ? 0.45 : 1)
                let p = CGPoint(x: b.p.x, y: H - b.p.y)
                // Glass, visible even when "off".
                let glass: CGFloat = back ? 3.2 : 4.2
                ctx.setFillColor(CGColor(red: c.0 * 0.55, green: c.1 * 0.55, blue: c.2 * 0.55, alpha: back ? 0.6 : 0.9))
                ctx.fillEllipse(in: CGRect(x: p.x - glass / 2, y: p.y - glass * 0.7, width: glass, height: glass * 1.4))
                // Glow.
                let on = l * brightness
                guard on > 0.03 else { continue }
                let s = (back ? 18 : 26) * (0.55 + 0.45 * on)
                ctx.setAlpha(min(1, on))
                ctx.draw(glows[ci], in: CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s))
                ctx.setAlpha(1)
            }
        }
        return ctx.makeImage()
    }

    // MARK: Ornaments

    func drawOrnaments(_ ornaments: [Ornament], time: Float) -> CGImage? {
        let ctx = ornamentContext
        ctx.clear(CGRect(origin: .zero, size: size))
        guard !ornaments.isEmpty else { return nil }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        for o in ornaments {
            let r = CGFloat(o.size) * size.width
            let seed = CGFloat(abs(o.id.hashValue % 1000)) / 1000 * 6.28
            let threadLength = r * 1.4 + 10
            // Hook point above the ball; the ball sways about it.
            let ball0 = CGPoint(x: o.position.x * size.width, y: size.height - o.position.y * size.height)
            let hook = CGPoint(x: ball0.x, y: ball0.y + r + threadLength)
            let angle = sin(CGFloat(time) * 1.3 + seed) * 0.07
            let center = CGPoint(x: hook.x + sin(angle) * (threadLength + r), y: hook.y - cos(angle) * (threadLength + r))
            let capTop = CGPoint(x: hook.x + sin(angle) * threadLength, y: hook.y - cos(angle) * threadLength)

            ctx.setStrokeColor(CGColor(red: 0.85, green: 0.75, blue: 0.45, alpha: 0.9))
            ctx.setLineWidth(1)
            ctx.beginPath(); ctx.move(to: hook); ctx.addLine(to: capTop); ctx.strokePath()

            let (cr, cg, cb) = o.color.rgb
            let ballRect = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
            // Shadow on the wall.
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: r * 0.25, height: -r * 0.35), blur: r * 0.8,
                          color: CGColor(gray: 0, alpha: 0.45))
            ctx.setFillColor(CGColor(red: cr * 0.5, green: cg * 0.5, blue: cb * 0.5, alpha: 1))
            ctx.fillEllipse(in: ballRect)
            ctx.restoreGState()
            // Shiny sphere.
            ctx.saveGState()
            ctx.addEllipse(in: ballRect)
            ctx.clip()
            let gradient = CGGradient(colorsSpace: cs, colors: [
                CGColor(colorSpace: cs, components: [1, 1, 1, 1])!,
                CGColor(colorSpace: cs, components: [min(1, cr * 1.3 + 0.15), min(1, cg * 1.3 + 0.15), min(1, cb * 1.3 + 0.15), 1])!,
                CGColor(colorSpace: cs, components: [cr, cg, cb, 1])!,
                CGColor(colorSpace: cs, components: [cr * 0.35, cg * 0.35, cb * 0.35, 1])!,
            ] as CFArray, locations: [0, 0.12, 0.5, 1])!
            let highlight = CGPoint(x: center.x - r * 0.35, y: center.y + r * 0.35)
            ctx.drawRadialGradient(gradient, startCenter: highlight, startRadius: 0, endCenter: center,
                                   endRadius: r * 1.05, options: [.drawsAfterEndLocation])
            ctx.restoreGState()
            // Cap.
            let capW = r * 0.5, capH = max(3, r * 0.28)
            ctx.saveGState()
            ctx.translateBy(x: capTop.x, y: capTop.y)
            ctx.rotate(by: -angle)
            ctx.setFillColor(CGColor(red: 0.75, green: 0.68, blue: 0.45, alpha: 1))
            ctx.fill(CGRect(x: -capW / 2, y: -capH - r * 0.02, width: capW, height: capH))
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }
}
