import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Metal

/// Turns camera + person mask + simulation state into the final frame.
final class SnowRenderer {
    let outputSize = CGSize(width: 1280, height: 720)
    var bounds: CGRect { CGRect(origin: .zero, size: outputSize) }

    let simWidth: Int
    let simHeight: Int
    let lumBytes: UnsafeMutablePointer<UInt8>
    let maskBytes: UnsafeMutablePointer<UInt8>
    private let gridBytes: UnsafeMutablePointer<UInt8>

    let ciContext: CIContext
    private var pool: CVPixelBufferPool?
    private let gray = CGColorSpaceCreateDeviceGray()
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    // Flakes are drawn with Core Graphics at half resolution then upscaled.
    private let overlayScale: CGFloat = 0.5
    private let backContext: CGContext
    private let sprite: CGImage
    private let softSprite: CGImage
    private let driftContext: CGContext
    private let lights: LightsRenderer

    init(simWidth: Int, simHeight: Int) {
        self.simWidth = simWidth
        self.simHeight = simHeight
        let n = simWidth * simHeight
        lumBytes = .allocate(capacity: n); lumBytes.initialize(repeating: 0, count: n)
        maskBytes = .allocate(capacity: n); maskBytes.initialize(repeating: 0, count: n)
        gridBytes = .allocate(capacity: n); gridBytes.initialize(repeating: 0, count: n)

        if let device = MTLCreateSystemDefaultDevice() {
            ciContext = CIContext(mtlDevice: device, options: [.cacheIntermediates: false, .name: "XmasCam"])
        } else {
            ciContext = CIContext(options: [.cacheIntermediates: false])
        }

        let ow = Int(outputSize.width * overlayScale), oh = Int(outputSize.height * overlayScale)
        func makeContext() -> CGContext {
            CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        backContext = makeContext()
        sprite = SnowRenderer.makeSprite(hardness: 0.45)
        softSprite = SnowRenderer.makeSprite(hardness: 0.05)
        driftContext = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        lights = LightsRenderer(size: outputSize)

        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(outputSize.width),
            kCVPixelBufferHeightKey as String: Int(outputSize.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
    }

    deinit {
        lumBytes.deallocate(); maskBytes.deallocate(); gridBytes.deallocate()
    }

    private static func makeSprite(hardness: CGFloat) -> CGImage {
        let size = 32
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors,
                                  locations: [0, hardness, 1])!
        let c = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c,
                               endRadius: CGFloat(size) / 2, options: [])
        return ctx.makeImage()!
    }

    /// Scale/crop any image to fill the 16:9 output.
    func aspectFill(_ image: CIImage) -> CIImage {
        image.transformed(by: fillTransform(for: image.extent)).cropped(to: bounds)
    }

    /// Maps source pixel coordinates (origin bottom-left) to output pixels.
    func fillTransform(for e: CGRect) -> CGAffineTransform {
        let s = max(outputSize.width / e.width, outputSize.height / e.height)
        return CGAffineTransform(translationX: -e.minX, y: -e.minY)
            .concatenating(CGAffineTransform(scaleX: s, y: s))
            .concatenating(CGAffineTransform(translationX: (outputSize.width - e.width * s) / 2,
                                             y: (outputSize.height - e.height * s) / 2))
    }

    /// Downsample camera luminance and person mask to the simulation grid.
    func sampleScene(camera: CIImage, mask: CIImage) {
        let scale = CGFloat(simWidth) / outputSize.width
        let gridRect = CGRect(x: 0, y: 0, width: simWidth, height: simHeight)
        let small = camera
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        ciContext.render(small, toBitmap: lumBytes, rowBytes: simWidth, bounds: gridRect, format: .L8, colorSpace: gray)
        let smallMask = mask.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        ciContext.render(smallMask, toBitmap: maskBytes, rowBytes: simWidth, bounds: gridRect, format: .L8, colorSpace: gray)
    }

    private func gridImage(_ source: UnsafeMutablePointer<UInt8>, nearest: Bool) -> CIImage {
        let n = simWidth * simHeight
        for i in 0..<n { gridBytes[i] = source[i] != 0 ? 255 : 0 }
        let image = CIImage(bitmapData: Data(bytes: gridBytes, count: n), bytesPerRow: simWidth,
                            size: CGSize(width: simWidth, height: simHeight), format: .L8, colorSpace: nil)
        let sx = outputSize.width / CGFloat(simWidth), sy = outputSize.height / CGFloat(simHeight)
        return (nearest ? image.samplingNearest() : image.samplingLinear())
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
    }

    private func displayImage(_ source: UnsafeMutablePointer<Float>) -> CIImage {
        let n = simWidth * simHeight
        for i in 0..<n { gridBytes[i] = UInt8(max(0, min(255, source[i] * 255))) }
        let image = CIImage(bitmapData: Data(bytes: gridBytes, count: n), bytesPerRow: simWidth,
                            size: CGSize(width: simWidth, height: simHeight), format: .L8, colorSpace: nil)
        let sx = outputSize.width / CGFloat(simWidth), sy = outputSize.height / CGFloat(simHeight)
        return image.samplingLinear().transformed(by: CGAffineTransform(scaleX: sx, y: sy))
    }

    private func drawFlakes(_ flakes: [Flake], into ctx: CGContext, sizeScale: CGFloat, time: Float) -> CIImage {
        let ow = CGFloat(ctx.width), oh = CGFloat(ctx.height)
        ctx.clear(CGRect(x: 0, y: 0, width: ow, height: oh))
        let cell = ow / CGFloat(simWidth)
        for f in flakes {
            let s = CGFloat(f.size) * overlayScale * sizeScale
            let px = CGFloat(f.x) * cell
            let py = oh - CGFloat(f.y) * cell
            // Flakes glint as they tumble; distant ones are softer and dimmer.
            let glint = CGFloat(0.8 + 0.2 * sinf(time * (2.5 + f.phase * 0.5) + f.phase * 7))
            ctx.setAlpha((f.depth == 0 ? 0.6 : 0.92) * glint)
            // A touch of motion blur along the direction of travel.
            let stretch = 1 + min(0.5, CGFloat(f.vy) * 0.35)
            ctx.draw(f.depth == 0 ? softSprite : sprite,
                     in: CGRect(x: px - s / 2, y: py - s * stretch / 2, width: s, height: s * stretch))
        }
        guard let cg = ctx.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: 1 / overlayScale, y: 1 / overlayScale))
    }

    /// Colour a grey coverage mask as snow: bright lit tops, cool blue-grey body.
    private func snowLayer(alpha: CIImage, rim: CGFloat) -> CIImage {
        let R = bounds
        let black = CIImage(color: .black).cropped(to: R)
        let above = alpha.transformed(by: CGAffineTransform(translationX: 0, y: -rim)).composited(over: black).cropped(to: R)
        let tops = alpha.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: above.applyingFilter("CIColorInvert")])
            .clampedToExtent().applyingGaussianBlur(sigma: 2).cropped(to: R)
        let shade = CIImage(color: CIColor(red: 0.80, green: 0.86, blue: 0.95)).cropped(to: R)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: R)
        let color = white.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: shade, kCIInputMaskImageKey: tops])
        return color.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: R),
                                                                    kCIInputMaskImageKey: alpha])
    }

    private func driftAlpha(_ drifts: CornerDrifts) -> CIImage {
        let ctx = driftContext
        let w = CGFloat(ctx.width), h = CGFloat(ctx.height)
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let cw = CGFloat(drifts.columnWidth) * overlayScale
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: 0))
        ctx.addLine(to: CGPoint(x: 0, y: CGFloat(drifts.height[0]) * overlayScale))
        for (c, value) in drifts.height.enumerated() {
            ctx.addLine(to: CGPoint(x: (CGFloat(c) + 0.5) * cw, y: CGFloat(value) * overlayScale))
        }
        ctx.addLine(to: CGPoint(x: w, y: CGFloat(drifts.height[drifts.columns - 1]) * overlayScale))
        ctx.addLine(to: CGPoint(x: w, y: 0))
        ctx.closePath()
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillPath()
        guard let cg = ctx.makeImage() else { return CIImage(color: .black).cropped(to: bounds) }
        return CIImage(cgImage: cg)
            .transformed(by: CGAffineTransform(scaleX: 1 / overlayScale, y: 1 / overlayScale))
            .clampedToExtent().applyingGaussianBlur(sigma: 1.2).cropped(to: bounds)
    }

    func compose(camera: CIImage, mask: CIImage, sim: SnowSimulation, drifts: CornerDrifts,
                 lightStrings: [LightString], ornaments: [Ornament], sleigh: SantaSleigh, time: Float, mix: Float, hands: [HandCircle], params: SnowParams) -> CVPixelBuffer? {
        let R = bounds
        let clear = CIImage(color: .clear).cropped(to: R)

        // Settled snow: blur the blocky grid then re-threshold for soft, rounded drifts.
        let soft = displayImage(sim.display).clampedToExtent().applyingGaussianBlur(sigma: 2.6).cropped(to: R)
        let k: CGFloat = 2.6, bias: CGFloat = -0.75
        let alpha = soft.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
        ]).applyingFilter("CIColorClamp")

        // Background = room + settled snow + lights on the wall + flakes behind you.
        var background = snowLayer(alpha: alpha, rim: 7).composited(over: camera)
        if params.lightsOn, let ornamentsCG = lights.drawOrnaments(ornaments, time: time) {
            background = CIImage(cgImage: ornamentsCG).composited(over: background)
        }
        if params.lightsOn, let lightsCG = lights.draw(lightStrings, time: time, params: params) {
            let bulbs = CIImage(cgImage: lightsCG)
            let glow = bulbs.clampedToExtent().applyingGaussianBlur(sigma: 14).cropped(to: R)
            background = bulbs.composited(over: background)
                .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: glow])
                .cropped(to: R)
        }
        // Santa flies across the room: behind you and the falling snow, in front of the wall.
        let (sleighArt, sleighGlow) = sleigh.draw()
        if let sleighArt { background = CIImage(cgImage: sleighArt).composited(over: background) }
        if let sleighGlow {
            let sparkles = CIImage(cgImage: sleighGlow)
            let bloom = sparkles.clampedToExtent().applyingGaussianBlur(sigma: 7).cropped(to: R)
            background = sparkles.composited(over: background)
                .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: bloom])
                .cropped(to: R)
        }
        background = drawFlakes(sim.flakes, into: backContext, sizeScale: 0.5 * pow(4, CGFloat(params.flakeSize)), time: time).composited(over: background)

        // Put you back on top.
        let personMask = mask.clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: R)
        var result = camera.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: background,
                                                                           kCIInputMaskImageKey: personMask])

        // Corner snow banks sit in front of everything; your hands plough them.
        if params.cornerDrifts {
            result = snowLayer(alpha: driftAlpha(drifts), rim: 12).composited(over: result)
        }

        if params.showSurfaces {
            let red = CIImage(color: CIColor(red: 1, green: 0.1, blue: 0.1, alpha: 0.85)).cropped(to: R)
            let ledges = red.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: clear,
                                                                            kCIInputMaskImageKey: gridImage(sim.ledge, nearest: true)])
            result = ledges.composited(over: result)
            let green = CIImage(color: CIColor(red: 0.2, green: 1, blue: 0.3, alpha: 0.5))
            for h in hands {
                let dot = green.cropped(to: CGRect(x: h.center.x - 3, y: h.center.y - 3, width: 6, height: 6))
                result = dot.composited(over: result)
            }
        }

        // Fading effects in/out with the master switch.
        if mix < 0.999 {
            result = camera.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: result,
                                                                                kCIInputTimeKey: max(0, mix)])
        }
        return render(result)
    }

    /// Plain camera, for when effects are switched off.
    func passthrough(camera: CIImage) -> CVPixelBuffer? { render(camera) }

    private func render(_ image: CIImage) -> CVPixelBuffer? {
        let R = bounds
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        guard let out else { return nil }
        ciContext.render(image.cropped(to: R), to: out, bounds: R, colorSpace: sRGB)
        return out
    }
}
