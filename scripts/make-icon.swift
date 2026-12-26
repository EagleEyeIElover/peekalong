// Draws the app icon. Usage: swift make-icon.swift <out.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ r: Double, _ g: Double, _ b: Double) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }

for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let n = points * scale, u = CGFloat(n) / 1024
    let g = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.scaleBy(x: u, y: u)
    g.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil))
    g.clip()
    g.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(0.88, 0.45, 0.28), color(0.70, 0.25, 0.17)] as CFArray, locations: nil)!,
                         start: CGPoint(x: 200, y: 924), end: CGPoint(x: 824, y: 100), options: [])
    // The view: an open frame that has shifted towards the pointer.
    g.setStrokeColor(color(1, 0.95, 0.90))
    g.setLineWidth(46)
    g.setLineCap(.round)
    g.setLineJoin(.round)
    let r = CGRect(x: 262, y: 322, width: 500, height: 380), arm: CGFloat = 104
    for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1, 1), (r.minX, r.maxY, 1, -1), (r.maxX, r.maxY, -1, -1)] {
        g.addLines(between: [CGPoint(x: x + arm * dx, y: y), CGPoint(x: x, y: y), CGPoint(x: x, y: y + arm * dy)])
        g.strokePath()
    }
    g.setFillColor(color(1, 1, 1))
    g.setStrokeColor(color(1, 1, 1))
    g.setLineWidth(26)
    let tip = CGPoint(x: 446, y: 612)
    g.addLines(between: [tip, CGPoint(x: tip.x + 6, y: tip.y - 246), CGPoint(x: tip.x + 72, y: tip.y - 188), CGPoint(x: tip.x + 180, y: tip.y - 178)])
    g.closePath()
    g.drawPath(using: .fillStroke)
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
}
