import Foundation

/// User-tunable knobs. All 0…1 unless noted.
struct SnowParams: Equatable, Codable {
    var effectsOn = true              // master switch for everything
    var intensity: Float = 0.5        // how much snow falls
    var accumulation: Float = 0.35    // how quickly landed snow builds up
    var sensitivity: Float = 0.5      // how readily edges in the room count as surfaces
    var stickiness: Float = 0.6       // high = steep, clumpy drifts; low = snow slides off
    var melt: Float = 0.2             // slowly erodes piles so they don't grow forever
    var wind: Float = 0.0             // -1…1
    var flakeSize: Float = 0.5        // 0 = half size, 0.5 = normal, 1 = double
    var snowOnPerson = false          // let snow settle on your head and shoulders
    var showSurfaces = false          // debug: tint detected surfaces red
    var mirrorPreview = true
    var smooth60 = false              // run the camera at 60 fps when it supports it

    // Corner drifts
    var cornerDrifts = true
    var driftSize: Float = 0.5

    // Christmas lights
    var lightsOn = true
    var lightPattern: LightPattern = .show
    var lightColors: LightColors = .classic
    var lightBrightness: Float = 0.85

    // Santa's sleigh
    var sleighEnabled = true
    var sleighFrequency: Float = 0.5     // 0 = about every 5 min, 1 = about every 30 s
    var sleighSize: Float = 0.5
    var sleighSpeed: Float = 0.5
    var sleighSparkle: Float = 0.7
    var reindeerCount = 4
    var rudolph = true
}

struct XorShift {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    @inline(__always) mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
    @inline(__always) mutating func float() -> Float { Float(next() >> 40) / Float(1 << 24) }
    @inline(__always) mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * float() }
    @inline(__always) mutating func bool() -> Bool { next() & 1 == 0 }
}

struct Flake {
    var x: Float          // grid cells
    var y: Float          // grid cells, 0 = top
    var vx: Float = 0     // current velocity, cells per frame @30fps
    var vy: Float
    var terminal: Float   // fall speed in still air
    var size: Float       // diameter in output pixels
    var phase: Float
    var depth: UInt8      // 0 far, 1 mid (all snow stays behind the person)
    var sticky: Bool      // snow that slid/fell off a pile: always re-deposits
}

/// A coarse grid over the frame (row 0 = top). Each cell can hold settled snow,
/// be a detected surface ("ledge") or be covered by the person.
///
/// * The room's surfaces are found from a slowly-updated "clean plate" of the
///   background (only updated where the person isn't), looking for strong,
///   mostly-horizontal edges: shelf tops, monitor tops, picture frames, etc.
/// * Falling flakes are free particles. When one hits a surface or existing
///   snow it may settle into the grid.
/// * Settled snow behaves like sticky sand: unsupported snow falls, piles slump
///   sideways until they reach the angle of repose, and the surface slowly melts.
final class SnowSimulation {
    let width: Int
    let height: Int
    let count: Int

    let snow: UnsafeMutablePointer<UInt8>
    let ledge: UnsafeMutablePointer<UInt8>
    let person: UnsafeMutablePointer<UInt8>
    private let plate: UnsafeMutablePointer<Float>
    private let score: UnsafeMutablePointer<Float>
    private let gradient: UnsafeMutablePointer<Float>
    /// Settled snow eased over time, so snow fades in/out instead of popping a whole cell at once.
    let display: UnsafeMutablePointer<Float>
    private let seen: UnsafeMutablePointer<UInt8>       // plate pixel observed with nobody near it
    private let band: UnsafeMutablePointer<UInt8>
    /// Cells just above / beside the person. Surfaces here are ignored so snow can't pile on your head.
    let guardBand: UnsafeMutablePointer<UInt8>

    private(set) var flakes: [Flake] = []
    private var frameIndex = 0
    private var time: Float = 0
    private var spawnAccumulator: Float = 0
    private var rng = XorShift()
    private var blockPerson = false
    private var prefilled = false

    private let maxFlakes = 3000

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        count = width * height
        func alloc<T: Numeric>(_ type: T.Type) -> UnsafeMutablePointer<T> {
            let p = UnsafeMutablePointer<T>.allocate(capacity: width * height)
            p.initialize(repeating: 0, count: width * height)
            return p
        }
        snow = alloc(UInt8.self)
        ledge = alloc(UInt8.self)
        person = alloc(UInt8.self)
        plate = alloc(Float.self)
        score = alloc(Float.self)
        gradient = alloc(Float.self)
        display = alloc(Float.self)
        seen = alloc(UInt8.self)
        band = alloc(UInt8.self)
        guardBand = alloc(UInt8.self)
    }

    deinit {
        for p in [snow, ledge, person, seen, band, guardBand] { p.deallocate() }
        for p in [plate, score, gradient, display] { p.deallocate() }
    }

    func reset() {
        snow.update(repeating: 0, count: count)
        flakes.removeAll(keepingCapacity: true)
        prefilled = false
    }

    /// Forget the learned room (e.g. after moving the camera).
    func relearnScene() {
        seen.update(repeating: 0, count: count)
        score.update(repeating: 0, count: count)
        ledge.update(repeating: 0, count: count)
    }

    func fastForward(seconds: Float, params: SnowParams) {
        for _ in 0..<Int(seconds * 30) { step(params: params, dt: 1.0 / 30.0) }
    }

    @inline(__always) private func isBlocked(_ i: Int) -> Bool {
        snow[i] != 0
            || (ledge[i] != 0 && (blockPerson || guardBand[i] == 0))
            || (blockPerson && person[i] != 0)
    }

    // MARK: Scene understanding

    /// `lum` and `mask` are width×height 8-bit images, row 0 at the top.
    func updateScene(lum: UnsafePointer<UInt8>, mask: UnsafePointer<UInt8>, sensitivity: Float) {
        let W = width, H = height
        for i in 0..<count { person[i] = mask[i] > 110 ? 1 : 0 }

        // Guard band: up to 7 rows above anything person-ish (generous threshold catches hair),
        // widened sideways by 2 cells.
        for x in 0..<W {
            var distance = 1000
            for y in stride(from: H - 1, through: 0, by: -1) {
                let i = y * W + x
                distance = mask[i] > 25 ? 0 : distance + 1
                band[i] = distance <= 7 ? 1 : 0
            }
        }
        for y in 0..<H {
            for x in 0..<W {
                var g: UInt8 = 0
                for dx in -2...2 where x + dx >= 0 && x + dx < W { g |= band[y * W + x + dx] }
                guardBand[y * W + x] = g
            }
        }

        // Clean plate: only learn pixels when nobody is within ~5 cells of them. A pixel is never
        // trusted until it has actually been seen like that, so your outline can't become a "shelf".
        let r = 5
        for y in 0..<H {
            for x in 0..<W {
                let i = y * W + x
                var near = mask[i]
                if x >= r { near = max(near, mask[i - r]) }
                if x < W - r { near = max(near, mask[i + r]) }
                if y >= r { near = max(near, mask[i - r * W]) }
                if y < H - r { near = max(near, mask[i + r * W]) }
                if x >= r && y >= r { near = max(near, mask[i - r * W - r]) }
                if x < W - r && y >= r { near = max(near, mask[i - r * W + r]) }
                if near >= 25 { continue }
                let l = Float(lum[i]) * (1.0 / 255.0)
                if seen[i] == 0 {
                    plate[i] = l
                    seen[i] = 1
                } else {
                    plate[i] += (l - plate[i]) * 0.08
                }
            }
        }
        frameIndex += 1
        if frameIndex % 3 == 0 { detectLedges(sensitivity: sensitivity) }
    }

    private func detectLedges(sensitivity: Float) {
        let W = width, H = height
        let threshold: Float = 0.11 - 0.085 * sensitivity

        for y in 1..<(H - 1) {
            for x in 1..<(W - 1) {
                let i = y * W + x
                if (seen[i - W - 1] & seen[i - W] & seen[i - W + 1] & seen[i - 1] & seen[i + 1]
                    & seen[i + W - 1] & seen[i + W] & seen[i + W + 1]) == 0 {
                    gradient[i] = 0
                    continue
                }
                // Sobel-ish: vertical change (horizontal edges) vs horizontal change.
                let vy = ((plate[i + W - 1] - plate[i - W - 1])
                          + 2 * (plate[i + W] - plate[i - W])
                          + (plate[i + W + 1] - plate[i - W + 1])) * 0.25
                let hx = ((plate[i - W + 1] - plate[i - W - 1])
                          + 2 * (plate[i + 1] - plate[i - 1])
                          + (plate[i + W + 1] - plate[i + W - 1])) * 0.25
                let a = abs(vy)
                gradient[i] = (a > threshold && a > abs(hx) * 1.3) ? a : 0
            }
        }

        let margin = 3
        for y in margin..<(H - margin) {
            for x in 1..<(W - 1) {
                let i = y * W + x
                if person[i] != 0 { continue } // can't see it right now: keep what we knew
                let g = gradient[i]
                var edge: Float = 0
                // Thin to one-cell lines, and require a neighbour so lone specks are ignored.
                if g > 0, g >= gradient[i - W], g >= gradient[i + W] {
                    if gradient[i - 1] > 0 || gradient[i + 1] > 0
                        || gradient[i - 1 - W] > 0 || gradient[i + 1 - W] > 0
                        || gradient[i - 1 + W] > 0 || gradient[i + 1 + W] > 0 {
                        edge = 1
                    }
                }
                score[i] += (edge - score[i]) * 0.2
                ledge[i] = score[i] > 0.45 ? 1 : 0
            }
        }
    }

    // MARK: Simulation

    func step(params: SnowParams, dt: Float) {
        let W = width, H = height
        let frameScale = min(max(dt * 30, 0.25), 3)
        time += dt
        blockPerson = params.snowOnPerson

        if blockPerson {
            // Snow can't be inside you.
            for i in 0..<count where person[i] != 0 { snow[i] = 0 }
        }

        // Spawn.
        spawnAccumulator += params.intensity * params.intensity * 9 * frameScale
        while spawnAccumulator >= 1 {
            spawnAccumulator -= 1
            if flakes.count < maxFlakes { spawnFlake(params) }
        }

        // Start with the air already full of snow rather than a curtain falling from the top.
        if !prefilled {
            prefilled = true
            let target = Int(params.intensity * params.intensity * 9 * 420)
            for _ in 0..<min(target, maxFlakes) {
                spawnFlake(params)
                flakes[flakes.count - 1].y = rng.range(0, Float(H))
            }
        }

        // Move flakes through a gusty, swirling air field, and land them.
        let accumulateProbability = 0.02 + 0.6 * params.accumulation * params.accumulation
        let gust = params.wind * (0.65 + 0.35 * sinf(time * 0.23) + 0.2 * sinf(time * 0.61 + 1.7))
        var i = 0
        while i < flakes.count {
            var f = flakes[i]
            let depth = Float(f.depth)
            let parallax: Float = 0.6 + 0.4 * depth          // distant flakes cross the frame more slowly
            let (airX, airY) = air(x: f.x, y: f.y, gust: gust)
            // Tumbling: a small, irregular side-to-side flutter and speed wobble.
            let flutter = (sinf(time * (2.1 + f.phase * 0.35) + f.phase * 5)
                           + 0.5 * sinf(time * (3.7 + f.phase * 0.2) + f.phase * 2)) * 0.05 * (1 + depth)
            let targetVx = (airX + flutter) * parallax
            let targetVy = f.terminal * (1 + 0.22 * sinf(time * 1.6 + f.phase * 3)) + airY * parallax
            // Light flakes take a moment to catch up with the air (drag), which smooths everything.
            let response = min(1, (0.07 + 0.05 * depth) * frameScale)
            f.vx += (targetVx - f.vx) * response
            f.vy += (targetVy - f.vy) * response
            f.vy = max(f.vy, f.terminal * 0.25)
            f.x += f.vx * frameScale
            let newY = f.y + f.vy * frameScale
            var remove = false

            let cx = Int(f.x.rounded(.down))
            if cx >= 0, cx < W {
                var cy = Int(f.y.rounded(.down)) + 1
                let endY = Int(newY.rounded(.down))
                while cy <= endY {
                    let by = cy + 1
                    if by >= H { break }
                    if by >= 0 {
                        let bi = by * W + cx
                        if isBlocked(bi) {
                            let onSnow = snow[bi] != 0 || (blockPerson && person[bi] != 0)
                            let landChance: Float = onSnow ? 1 : (f.depth == 0 ? 0.35 : 0.65)
                            if f.sticky || rng.float() < landChance {
                                if cy >= 0 {
                                    let ci = cy * W + cx
                                    if !isBlocked(ci) && (f.sticky || rng.float() < accumulateProbability) {
                                        snow[ci] = 1
                                    }
                                }
                                remove = true
                                break
                            }
                        }
                    }
                    cy += 1
                }
            }
            f.y = newY
            if f.y > Float(H) + 4 || f.x < -Float(W) * 0.6 || f.x > Float(W) * 1.6 { remove = true }

            if remove {
                flakes[i] = flakes[flakes.count - 1]
                flakes.removeLast()
            } else {
                flakes[i] = f
                i += 1
            }
        }

        settle(params: params)

        // Ease the displayed snow toward the simulated snow.
        let ease = min(1, 0.18 * frameScale)
        for i in 0..<count {
            let target: Float = snow[i] != 0 ? 1 : 0
            display[i] += (target - display[i]) * ease
        }
    }

    /// Smooth pseudo-turbulence (cells/frame): global gusts plus slowly drifting eddies,
    /// so neighbouring flakes move together the way real snow does.
    @inline(__always) private func air(x: Float, y: Float, gust: Float) -> (Float, Float) {
        let sx = x * 0.045, sy = y * 0.045, t = time
        let swirlX = sinf(sy * 1.7 + t * 0.9) + 0.6 * sinf(sx * 0.9 - sy * 1.3 + t * 0.55 + 2.1)
        let swirlY = 0.5 * sinf(sx * 1.3 + t * 0.7 + 0.8) + 0.3 * sinf(sy * 2.1 - t * 0.4)
        return (gust * 0.6 + swirlX * 0.09, swirlY * 0.06)
    }

    private func spawnFlake(_ params: SnowParams) {
        let W = Float(width)
        let r = rng.float()
        let depth: UInt8 = r < 0.7 ? 0 : 1
        // With wind, spawn upwind off-screen so the frame stays evenly covered.
        let margin = abs(params.wind) * W * 0.6
        let x = params.wind >= 0 ? rng.range(-margin, W) : rng.range(0, W + margin)
        let (vy, size): (Float, Float)
        switch depth {
        case 0: (vy, size) = (rng.range(0.28, 0.5), rng.range(1.8, 3.4))
        default: (vy, size) = (rng.range(0.55, 0.85), rng.range(3.6, 6.0))
        }
        flakes.append(Flake(x: x, y: rng.range(-8, -1), vx: params.wind * 0.4, vy: vy, terminal: vy, size: size,
                            phase: rng.range(0, 6.28), depth: depth, sticky: false))
    }

    private func settle(params: SnowParams) {
        let W = width, H = height
        let slideProbability = 0.9 - 0.8 * params.stickiness
        let steep = params.stickiness > 0.5
        let meltProbability = params.melt * params.melt * 0.006

        for y in stride(from: H - 1, through: 0, by: -1) {
            let leftToRight = rng.bool()
            for k in 0..<W {
                let x = leftToRight ? k : W - 1 - k
                let i = y * W + x
                if snow[i] == 0 { continue }
                if y == H - 1 { snow[i] = 0; continue }

                let below = i + W
                if !isBlocked(below) {
                    // Lost its support (surface vanished / you moved): becomes a falling flake.
                    snow[i] = 0
                    if flakes.count < maxFlakes {
                        flakes.append(Flake(x: Float(x) + 0.5, y: Float(y), vy: 0.3, terminal: 0.8, size: 4.5,
                                            phase: rng.range(0, 6.28), depth: 1, sticky: true))
                    }
                    continue
                }

                // Melt from exposed surfaces.
                if (y == 0 || snow[i - W] == 0) && rng.float() < meltProbability {
                    snow[i] = 0
                    continue
                }

                // Slump sideways.
                if rng.float() < slideProbability {
                    let first = rng.bool() ? 1 : -1
                    if !trySlide(i: i, x: x, y: y, dir: first, steep: steep) {
                        _ = trySlide(i: i, x: x, y: y, dir: -first, steep: steep)
                    }
                }
            }
        }
    }

    @inline(__always) private func trySlide(i: Int, x: Int, y: Int, dir: Int, steep: Bool) -> Bool {
        let nx = x + dir
        if nx < 0 || nx >= width { return false }
        let side = i + dir
        let diagonal = i + width + dir
        if isBlocked(side) || isBlocked(diagonal) { return false }
        // "Steep" mode only slides when there's a drop of 2+ cells, giving ~60° drifts.
        if steep && y + 2 < height && isBlocked(diagonal + width) { return false }
        snow[i] = 0
        snow[diagonal] = 1
        return true
    }
}
