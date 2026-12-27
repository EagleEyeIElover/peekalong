import AVFoundation
import CoreImage
import Metal
import PeekalongCore

/// Everything needed to draw any frame. Immutable, so it can cross threads.
public struct Scene: Sendable {
    public var cursor: CursorTrack
    public var camera: CameraTrack
    public var style: Style
    /// In order of start time.
    public var captions: [Caption] = []
}

/// Where the recording sits in the finished picture.
struct Layout: Equatable {
    var canvas: CGSize
    var content: CGRect

    /// `shortSide` limits the output's shorter side. Recordings are never enlarged.
    init(source: CGSize, frame: FrameStyle, shortSide: CGFloat) {
        let margin = frame.margin * min(source.width, source.height)
        let full = CGSize(width: source.width + 2 * margin, height: source.height + 2 * margin)
        let scale = min(1, shortSide / min(full.width, full.height))
        func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2).rounded() * 2) }
        canvas = CGSize(width: even(full.width * scale), height: even(full.height * scale))
        content = margin == 0 ? CGRect(origin: .zero, size: canvas)
            : CGRect(origin: .zero, size: canvas).insetBy(dx: (margin * scale).rounded(), dy: (margin * scale).rounded())
    }
}

/// Draws one finished frame. The preview and the export both go through here.
final class FrameRenderer: @unchecked Sendable {
    private struct Key: Equatable { var layout: Layout; var style: Style }
    private let context: CIContext
    private let pointers = Dictionary(uniqueKeysWithValues: CursorStyle.allCases.map { ($0, CursorArt.image($0, height: 384)) })
    private let lock = NSLock()
    private var cached: (key: Key, backdrop: CIImage, mask: CIImage)?

    init() {
        // Colours pass straight through; source, backdrop and output share one colour space.
        let options: [CIContextOption: Any] = [.workingColorSpace: NSNull(), .cacheIntermediates: false]
        context = MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice: $0, options: options) } ?? CIContext(options: options)
    }

    /// `t` is in the original recording's time.
    func render(_ source: CVPixelBuffer, at t: Double, scene: Scene, layout: Layout, to output: CVPixelBuffer) {
        let bounds = CGRect(origin: .zero, size: layout.canvas), box = layout.content
        let image = CIImage(cvPixelBuffer: source, options: [.colorSpace: NSNull()])
        let size = image.extent.size, view = scene.camera.viewport(at: t)

        // Core Image counts from the bottom left; the viewport from the top left.
        let crop = CGRect(x: view.origin.x * size.width, y: (1 - view.origin.y - view.size) * size.height,
                          width: view.size * size.width, height: view.size * size.height)
        let sx = box.width / crop.width, sy = box.height / crop.height
        var picture = image.clampedToExtent()
            .transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: box.minX - crop.minX * sx, ty: box.minY - crop.minY * sy),
                         highQualityDownsample: sx < 0.6)

        let spot = scene.camera.spotlight(at: t)
        if scene.style.showcase != .off, spot.amount > 0.001 {
            picture = Showcaser.apply(scene.style, amount: spot.amount, around: (spot.point - view.origin) / view.size, to: picture, box: box)
        }

        if let c = scene.cursor.sample(at: t), c.opacity > 0, let pointer = pointers[scene.style.cursor] ?? nil {
            let q = (c.point - view.origin) / view.size
            let tip = CGPoint(x: box.minX + q.x * box.width, y: box.maxY - q.y * box.height)
            // Sized against the picture so it stays readable on large displays.
            let height = min(box.width, box.height) * 0.036 * scene.style.cursorSize * view.scale * (1 - 0.14 * c.press)
            let k = height / 384, hot = CursorArt.hotSpot(scene.style.cursor)
            picture = pointer
                .transformed(by: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: tip.x - hot.x * height,
                                                   ty: tip.y - (1 - hot.y) * height), highQualityDownsample: true)
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: c.opacity, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: c.opacity, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: c.opacity, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: c.opacity),
                ])
                .composited(over: picture)
        }
        picture = picture.cropped(to: box)

        if scene.style.frame != .none {
            let art = artwork(Key(layout: layout, style: scene.style))
            picture = picture.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: art.backdrop, kCIInputMaskImageKey: art.mask,
            ])
        }
        if let text = CaptionArt.image(scene.captions, at: t, look: scene.style.captions, canvas: layout.canvas) {
            picture = text.composited(over: picture)
        }
        context.render(picture, to: output, bounds: bounds, colorSpace: nil)
    }

    private func artwork(_ key: Key) -> (backdrop: CIImage, mask: CIImage) {
        lock.lock()
        defer { lock.unlock() }
        if let cached, cached.key == key { return (cached.backdrop, cached.mask) }
        let bounds = CGRect(origin: .zero, size: key.layout.canvas), unit = min(bounds.width, bounds.height)
        let shape = CGPath(roundedRect: key.layout.content, cornerWidth: unit * 0.014, cornerHeight: unit * 0.014, transform: nil)
        let (first, second) = key.style.backdrop.colors
        let backdrop = draw(bounds.size) { g in
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [rgb(first), rgb(second)] as CFArray, locations: nil)!
            g.drawLinearGradient(gradient, start: CGPoint(x: 0, y: bounds.maxY), end: CGPoint(x: bounds.maxX, y: 0), options: [])
            g.setShadow(offset: CGSize(width: 0, height: -unit * 0.008), blur: unit * 0.035, color: CGColor(gray: 0, alpha: 0.4))
            g.setFillColor(CGColor(gray: 0, alpha: 1))
            g.addPath(shape)
            g.fillPath()
        }
        let mask = draw(bounds.size) { g in
            g.setFillColor(CGColor(gray: 0, alpha: 1))
            g.fill(bounds)
            g.setFillColor(CGColor(gray: 1, alpha: 1))
            g.addPath(shape)
            g.fillPath()
        }
        cached = (key, backdrop, mask)
        return (backdrop, mask)
    }
}

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
}

func bitmap(_ size: CGSize, _ body: (CGContext) -> Void) -> CGImage {
    let g = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    body(g)
    return g.makeImage()!
}

func draw(_ size: CGSize, _ body: (CGContext) -> Void) -> CIImage {
    CIImage(cgImage: bitmap(size, body), options: [.colorSpace: NSNull()])
}

/// Pointers, drawn from scratch so they stay sharp at any zoom.
public enum CursorArt {
    /// The point that does the clicking, as a fraction of the image height from the top left.
    static func hotSpot(_ style: CursorStyle) -> CGPoint {
        style == .dot || style == .ring ? CGPoint(x: 0.5, y: 0.5) : CGPoint(x: 0.13, y: 0.1)
    }

    static func image(_ style: CursorStyle, height: CGFloat) -> CIImage? {
        picture(style, height: height).map { CIImage(cgImage: $0, options: [.colorSpace: NSNull()]) }
    }

    /// `centered` puts the middle of the arrow, not its tip, where the eye expects it. For buttons, never for video.
    public static func picture(_ style: CursorStyle, height h: CGFloat, centered: Bool = false) -> CGImage? {
        let white = CGColor(gray: 1, alpha: 1), ink = rgb(0x1B1C20), coral = rgb(0xE0563A)
        let fill: CGColor, edge: CGColor
        switch style {
        case .hidden: return nil
        case .dark: (fill, edge) = (ink, white)
        case .light: (fill, edge) = (white, ink)
        case .coral: (fill, edge) = (coral, white)
        case .dot, .ring: (fill, edge) = (coral, white)
        }
        return bitmap(CGSize(width: h, height: h)) { g in
            let shadow = CGSize(width: 0, height: -h * 0.02)
            if style == .dot || style == .ring {
                let r = CGRect(x: 0, y: 0, width: h, height: h).insetBy(dx: h * 0.2, dy: h * 0.2)
                g.setShadow(offset: shadow, blur: h * 0.05, color: CGColor(gray: 0, alpha: 0.35))
                g.setStrokeColor(edge)
                g.setLineWidth(h * (style == .dot ? 0.06 : 0.15))
                g.strokeEllipse(in: r)
                g.setShadow(offset: .zero, blur: 0, color: nil)
                if style == .dot {
                    g.setFillColor(fill)
                    g.fillEllipse(in: r)
                } else {
                    g.setStrokeColor(fill)
                    g.setLineWidth(h * 0.08)
                    g.strokeEllipse(in: r)
                }
                return
            }
            let tip = centered ? CGPoint(x: 0.25, y: 0.16) : hotSpot(style) // the arrow is 0.5 wide and 0.68 tall
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (tip.x + x) * h, y: (1 - tip.y - y) * h) }
            let path = CGMutablePath()
            path.addLines(between: [p(0, 0), p(0.02, 0.68), p(0.2, 0.52), p(0.5, 0.49)])
            path.closeSubpath()
            g.setLineJoin(.round)
            g.addPath(path)
            g.setShadow(offset: shadow, blur: h * 0.05, color: CGColor(gray: 0, alpha: 0.45))
            g.setStrokeColor(edge)
            g.setLineWidth(h * 0.13)
            g.strokePath()
            g.setShadow(offset: .zero, blur: 0, color: nil)
            g.addPath(path)
            g.setFillColor(fill)
            g.setStrokeColor(fill)
            g.setLineWidth(h * 0.03)
            g.drawPath(using: .fillStroke)
        }
    }
}
