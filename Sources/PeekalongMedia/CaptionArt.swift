import AppKit
import CoreImage
import PeekalongCore

/// Draws the current caption with its style and animation.
public enum CaptionArt {
    static func image(_ captions: [Caption], at t: Double, look: CaptionLook, canvas: CGSize) -> CIImage? {
        // Captions are in order, so find the last one that has begun.
        var lo = 0, hi = captions.count
        while lo < hi { let m = (lo + hi) / 2; if captions[m].start <= t { lo = m + 1 } else { hi = m } }
        guard lo > 0, t < captions[lo - 1].end, let art = strip(captions[lo - 1], at: t, look: look, canvas: canvas) else { return nil }
        let image = CIImage(cgImage: art, options: [.colorSpace: NSNull()]), height = CGFloat(art.height)
        let y: CGFloat = switch look.position {
        case .bottom: canvas.height * 0.045
        case .middle: (canvas.height - height) / 2
        case .top: canvas.height * 0.955 - height
        }
        return image.transformed(by: CGAffineTransform(translationX: ((canvas.width - CGFloat(art.width)) / 2).rounded(), y: y.rounded()))
    }

    private struct Placed { var word: Word; var line: CTLine; var x, width: CGFloat }

    /// The caption alone on a clear background, as wide as the picture.
    public static func strip(_ caption: Caption, at t: Double, look: CaptionLook, canvas: CGSize) -> CGImage? {
        let size: CGFloat = min(canvas.width, canvas.height) * 0.05 * CGFloat(look.size)
        let weight: NSFont.Weight = look.style == .bold ? .black : .semibold
        let font = NSFont.systemFont(ofSize: size, weight: weight), ink = NSColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1)
        let color = look.style == .paper ? ink : NSColor.white
        func line(_ text: String, _ color: NSColor) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }
        func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }

        let gap = size * 0.27, limit = canvas.width * 0.82, rowHeight = size * 1.32
        let words = caption.words.map { w in let l = line(w.text, color); return (w, l, width(l)) }
        func wrap(_ limit: CGFloat) -> [[Placed]] {
            var rows: [[Placed]] = [[]], x: CGFloat = 0
            for (word, l, w) in words {
                if x > 0, x + w > limit { rows.append([]); x = 0 }
                rows[rows.count - 1].append(Placed(word: word, line: l, x: x, width: w))
                x += w + gap
            }
            return rows
        }
        // The narrowest width that needs no extra row, so no word is left alone on the last one.
        var rows = wrap(limit)
        if rows.count > 1 {
            for step in 1..<20 {
                let tighter = wrap(limit * (1 - CGFloat(step) * 0.04))
                if tighter.count > rows.count { break }
                rows = tighter
            }
        }
        let widths = rows.map { ($0.last?.x ?? 0) + ($0.last?.width ?? 0) }, widest = widths.max() ?? 0
        guard widest > 0 else { return nil }
        let pad = CGSize(width: size * 0.55, height: size * 0.3)
        let margin: CGFloat = size * 0.7 // room for shadows and movement
        let text: CGFloat = rowHeight * CGFloat(rows.count)
        let block = CGRect(x: 0, y: 0, width: widest, height: text).insetBy(dx: -pad.width, dy: -pad.height).size
        let full = CGSize(width: ceil(block.width + 2 * margin), height: ceil(block.height + 2 * margin))

        func ease(_ u: Double) -> CGFloat { let v = min(max(u, 0), 1); return CGFloat(1 - pow(1 - v, 3)) }
        let entering = ease((t - caption.start) / 0.28), leaving = ease((caption.end - t) / 0.16)
        let animated = look.animation != .none
        return bitmap(full) { g in
            g.setAlpha(animated ? min(entering, leaving) : 1)
            if look.animation == .rise { g.translateBy(x: 0, y: -(1 - entering) * margin * 0.8) }
            g.beginTransparencyLayer(auxiliaryInfo: nil)
            let plate = CGRect(x: margin, y: margin, width: block.width, height: block.height), corner = size * 0.34
            if look.style == .plate || look.style == .paper {
                g.setFillColor(look.style == .plate ? CGColor(gray: 0.05, alpha: 0.78) : rgb(0xF7F1E3))
                g.addPath(CGPath(roundedRect: plate, cornerWidth: corner, cornerHeight: corner, transform: nil))
                g.fillPath()
            }
            for (r, row) in rows.enumerated() {
                let left = (full.width - widths[r]) / 2, base = plate.maxY - pad.height - rowHeight * CGFloat(r + 1) + size * 0.36
                for p in row {
                    let w = p.word, spoken = t >= w.start, current = spoken && t < w.end
                    var text = p.line, scale: CGFloat = 1
                    switch look.animation {
                    case .pop:
                        guard spoken else { continue }
                        // Overshoot a touch, then settle.
                        let u = min((t - w.start) / 0.22, 1)
                        scale = CGFloat(1 - 0.6 * pow(1 - u, 3) + 0.12 * sin(u * .pi))
                    case .type:
                        guard spoken else { continue }
                        let share = min(1, (t - w.start) / max(0.05, (w.end - w.start) * 0.7))
                        text = line(String(w.text.prefix(max(1, Int((Double(w.text.count) * share).rounded(.up))))), color)
                    case .highlight where current:
                        let pill = CGRect(x: left + p.x - size * 0.13, y: base - size * 0.29, width: p.width + size * 0.26, height: size * 1.18)
                        g.setFillColor(rgb(0xD9532F))
                        g.addPath(CGPath(roundedRect: pill, cornerWidth: size * 0.22, cornerHeight: size * 0.22, transform: nil))
                        g.fillPath()
                        text = line(w.text, .white)
                    default: break
                    }
                    g.saveGState()
                    g.translateBy(x: left + p.x + p.width / 2, y: base + size * 0.35)
                    g.scaleBy(x: scale, y: scale)
                    g.translateBy(x: -p.width / 2, y: -size * 0.35)
                    if look.style == .plain { g.setShadow(offset: CGSize(width: 0, height: -size * 0.04), blur: size * 0.22, color: CGColor(gray: 0, alpha: 0.9)) }
                    if look.style == .bold {
                        g.setTextDrawingMode(.stroke)
                        g.setLineJoin(.round)
                        g.setLineWidth(size * 0.2)
                        g.setStrokeColor(ink.cgColor)
                        g.textPosition = .zero
                        for run in CTLineGetGlyphRuns(text) as! [CTRun] { drawOutline(run, in: g) }
                        g.setTextDrawingMode(.fill)
                    }
                    g.textPosition = .zero
                    CTLineDraw(text, g)
                    g.restoreGState()
                }
            }
            g.endTransparencyLayer()
        }
    }

    private static func drawOutline(_ run: CTRun, in g: CGContext) {
        let n = CTRunGetGlyphCount(run), font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        var glyphs = [CGGlyph](repeating: 0, count: n), positions = [CGPoint](repeating: .zero, count: n)
        CTRunGetGlyphs(run, CFRange(), &glyphs)
        CTRunGetPositions(run, CFRange(), &positions)
        CTFontDrawGlyphs(font, glyphs, positions, n, g)
    }
}
