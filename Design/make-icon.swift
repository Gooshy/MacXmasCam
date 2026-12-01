import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil)!
let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
let W = img.width, H = img.height
var px = [UInt8](repeating: 0, count: W * H * 4)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))   // row 0 = top in memory

// Background colour: average of the four corners.
var bg = [Double](repeating: 0, count: 3); var n = 0.0
for (cx, cy) in [(0, 0), (W - 40, 0), (0, H - 40), (W - 40, H - 40)] {
    for y in cy..<cy + 40 { for x in cx..<cx + 40 { let i = (y * W + x) * 4; for c in 0..<3 { bg[c] += Double(px[i + c]) }; n += 1 } }
}
bg = bg.map { $0 / n }
func dist(_ x: Int, _ y: Int) -> Double {
    let i = (y * W + x) * 4
    return sqrt((0..<3).reduce(0.0) { $0 + pow(Double(px[i + $1]) - bg[$1], 2) })
}
// Tile box: rows/columns that are mostly not background.
func dense(_ count: Int, _ len: Int) -> Bool { Double(count) > 0.5 * Double(len) }
var rows = [Int](), cols = [Int]()
for y in 0..<H { var c = 0; for x in 0..<W where dist(x, y) > 30 { c += 1 }; if dense(c, W) { rows.append(y) } }
for x in 0..<W { var c = 0; for y in 0..<H where dist(x, y) > 30 { c += 1 }; if dense(c, H) { cols.append(x) } }
let top = rows.first!, bottom = rows.last!, left = cols.first!, right = cols.last!
let tw = Double(right - left), th = Double(bottom - top)
print("bg", bg.map { Int($0) }, "tile", left, top, right, bottom)

// Alpha: solid inside the tile's rounded rect (inset), elsewhere by difference from the background.
let radius = 0.2 * min(tw, th), inset = 6.0
func insideRounded(_ x: Double, _ y: Double) -> Double {
    let l = Double(left) + inset, r = Double(right) - inset, t = Double(top) + inset, b = Double(bottom) - inset
    let rr = radius - inset
    let qx = max(l + rr - x, 0, x - (r - rr)), qy = max(t + rr - y, 0, y - (b - rr))
    let d = sqrt(qx * qx + qy * qy) - rr      // <0 inside
    return min(1, max(0, 0.5 - d))
}
var out = [UInt8](repeating: 0, count: W * H * 4)
for y in 0..<H { for x in 0..<W {
    let i = (y * W + x) * 4
    let fg = min(1, max(0, (dist(x, y) - 14) / 40))
    let a = max(insideRounded(Double(x), Double(y)), fg)
    for c in 0..<3 { out[i + c] = UInt8(Double(px[i + c]) * a) }   // premultiplied
    out[i + 3] = UInt8(a * 255)
}}
let cut = CGContext(data: &out, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!

// Place on a 1024 canvas: tile scaled to Apple's 824 pt icon grid, centred.
let S = 1024.0, tile = 824.0
let scale = tile / max(tw, th)
let canvas = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
canvas.interpolationQuality = .high
let cx = (Double(left) + tw / 2) * scale, cy = (Double(H - bottom) + th / 2) * scale   // CG y-up
canvas.draw(cut, in: CGRect(x: S / 2 - cx, y: S / 2 - cy, width: Double(W) * scale, height: Double(H) * scale))
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[2]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, canvas.makeImage()!, nil)
CGImageDestinationFinalize(dest)
