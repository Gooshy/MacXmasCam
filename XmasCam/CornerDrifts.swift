import CoreGraphics
import Foundation

/// A hand joint as a circle in output pixels (origin bottom-left, like Core Image).
struct HandCircle {
    var center: CGPoint
    var radius: CGFloat
}

/// Snow banks curving up into the bottom-left and bottom-right corners of the frame,
/// drawn in front of everything (like snow on a window sill). Hands plough through them:
/// snow under a hand is pushed sideways, heaps up, slumps, then the banks slowly refill.
///
/// Modelled as a 1-D height field (one column per 4 output pixels).
final class CornerDrifts {
    let columns: Int
    let frameSize: CGSize
    private(set) var height: [Float]    // output pixels above the bottom edge
    private var target: [Float]
    private let noise: [Float]
    private var configuredSize: Float = -1
    private var maxHeight: Float = 0

    var columnWidth: Float { Float(frameSize.width) / Float(columns) }

    init(columns: Int = 320, frameSize: CGSize) {
        self.columns = columns
        self.frameSize = frameSize
        height = [Float](repeating: 0, count: columns)
        target = [Float](repeating: 0, count: columns)
        noise = (0..<columns).map { c in
            let x = Float(c) / Float(columns)
            return 0.5 * sinf(x * 23 + 1.3) + 0.3 * sinf(x * 57 + 0.4) + 0.2 * sinf(x * 131 + 2.2)
        }
    }

    private func configure(size: Float) {
        guard size != configuredSize else { return }
        configuredSize = size
        maxHeight = Float(frameSize.height) * (0.08 + 0.2 * size)
        let reach: Float = 0.18 + 0.16 * size          // how far in from each side the bank extends
        for c in 0..<columns {
            let u = (Float(c) + 0.5) / Float(columns)
            let d = min(u, 1 - u) / reach               // 0 at the screen edge, 1 where the bank ends
            guard d < 1 else { target[c] = 0; continue }
            let k = 1 - d
            let shape = 0.55 * k * k + 0.45 * k * k * (3 - 2 * k)   // concave sweep up into the corner
            target[c] = maxHeight * shape * (1 + 0.06 * noise[c])
        }
    }

    func fill(size: Float) {
        configure(size: size)
        height = target
    }

    func clear() {
        height = [Float](repeating: 0, count: columns)
    }

    func step(params: SnowParams, hands: [HandCircle], dt: Float) {
        configure(size: params.driftSize)

        // Banks start empty and build up only while it's snowing (heavier snow = faster);
        // ploughed-up heaps slowly settle back to the curve.
        let regrow = 0.16 * params.intensity * params.intensity * maxHeight * dt
        let settle = min(1, 0.15 * dt)
        for c in 0..<columns {
            if height[c] < target[c] {
                height[c] = min(target[c], height[c] + regrow)
            } else {
                height[c] -= (height[c] - target[c]) * settle
            }
        }

        push(hands)
        relax(slope: columnWidth * (0.9 + 1.4 * params.stickiness))
    }

    private func push(_ hands: [HandCircle]) {
        let cw = columnWidth
        for h in hands {
            let cx = Float(h.center.x), cy = Float(h.center.y), r = Float(h.radius)
            guard cy - r < maxHeight * 1.6 else { continue }
            let c0 = max(0, Int((cx - r) / cw)), c1 = min(columns - 1, Int((cx + r) / cw))
            guard c0 <= c1 else { continue }
            for c in c0...c1 {
                let dx = (Float(c) + 0.5) * cw - cx
                guard abs(dx) < r else { continue }
                let floor = max(0, cy - (r * r - dx * dx).squareRoot())
                guard height[c] > floor else { continue }
                let excess = height[c] - floor
                height[c] = floor
                // Shove it just past the edge of the hand, away from its centre.
                let reach = Int(((r - abs(dx)) / cw).rounded(.up)) + 1
                let dest = c + (dx >= 0 ? reach : -reach)
                if dest >= 0 && dest < columns { height[dest] += excess }   // else: pushed off-screen
            }
        }
    }

    /// Limit the slope between neighbouring columns (angle of repose), conserving snow.
    private func relax(slope: Float) {
        for pass in 0..<16 {
            let forward = pass % 2 == 0
            for k in 0..<(columns - 1) {
                let c = forward ? k : columns - 2 - k
                let d = height[c] - height[c + 1]
                if d > slope {
                    let t = (d - slope) * 0.5
                    height[c] -= t; height[c + 1] += t
                } else if d < -slope {
                    let t = (-slope - d) * 0.5
                    height[c] += t; height[c + 1] -= t
                }
            }
        }
    }
}
