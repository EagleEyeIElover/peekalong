import AppKit

/// Symbols rarely sit in the middle of their own image. This measures what is actually drawn and centres that, in
/// one size for every state, so the icon lines up with its neighbours and never shifts.
@MainActor
enum MenuBarIcon {
    private static let size = NSSize(width: 16, height: 16)
    private static var made: [String: NSImage] = [:]

    static func image(_ symbol: String, _ description: String) -> NSImage? {
        if let image = made[symbol] { return image }
        guard let source = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) else { return nil }
        let drawn = ink(source), spot = NSPoint(x: size.width / 2 - drawn.midX, y: size.height / 2 - drawn.midY)
        let image = NSImage(size: size, flipped: false) { _ in
            source.draw(in: NSRect(origin: spot, size: source.size))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        made[symbol] = image
        return image
    }

    /// The part of an image that isn't transparent, in points from the bottom left.
    static func ink(_ image: NSImage) -> NSRect {
        let scale = 8.0, w = Int((image.size.width * scale).rounded(.up)), h = Int((image.size.height * scale).rounded(.up))
        let whole = NSRect(origin: .zero, size: image.size)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let data = rep.bitmapData else { return whole }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: whole)
        NSGraphicsContext.restoreGraphicsState()
        var left = w, right = -1, top = h, bottom = -1
        for y in 0..<h { for x in 0..<w where data[y * rep.bytesPerRow + x * 4 + 3] > 64 {
            left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
        } }
        guard right >= 0 else { return whole }
        return NSRect(x: Double(left) / scale, y: Double(h - 1 - bottom) / scale, width: Double(right - left + 1) / scale, height: Double(bottom - top + 1) / scale)
    }
}
