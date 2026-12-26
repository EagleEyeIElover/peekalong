import CoreImage
import PeekalongCore

/// Showcase mode: keeps one area clear and softens everything around it.
enum Showcaser {
    /// `q` is the thing being shown, 0...1 within the view from the top left.
    static func apply(_ style: Style, amount: Double, around q: V2, to picture: CIImage, box: CGRect) -> CIImage {
        let unit = min(box.width, box.height), a = CGFloat(amount)
        let size = CGSize(width: box.width * style.showcaseSize, height: box.height * style.showcaseSize)
        // Slide the clear area inside the picture when the subject is near an edge.
        let x = min(max(q.x * box.width, size.width / 2), box.width - size.width / 2)
        let y = min(max(q.y * box.height, size.height / 2), box.height - size.height / 2)
        let clear = CGRect(x: box.minX + x - size.width / 2, y: box.maxY - y - size.height / 2, width: size.width, height: size.height)

        let sharp = picture.cropped(to: box)
        func blurred(_ strength: CGFloat) -> CIImage {
            sharp.clampedToExtent().applyingGaussianBlur(sigma: unit * strength * a).cropped(to: box)
        }
        func shade(_ alpha: CGFloat) -> CIImage { CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: alpha * a)).cropped(to: box) }
        let around: CIImage
        switch style.showcase {
        case .off: return picture
        case .blur: around = shade(0.12).composited(over: blurred(0.018))
        case .dim: around = shade(0.68).composited(over: sharp)
        case .noise:
            // Still grain. Moving static would draw the eye away from the subject and ruin compression.
            let size = max(1, unit / 500), random = CIFilter(name: "CIRandomGenerator")!.outputImage!, cover = 0.6 * a
            let level = CIVector(x: 0.55, y: 0, z: 0, w: 0), base = 0.18
            let grain = random.settingAlphaOne(in: random.extent)
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": level, "inputGVector": level, "inputBVector": level, "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: base, y: base, z: base, w: cover),
                ]).transformed(by: CGAffineTransform(scaleX: size, y: size)).cropped(to: box)
            around = grain.composited(over: blurred(0.012))
        }
        let feather = unit * 0.012
        let mask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: clear), "inputRadius": unit * 0.03, "inputColor": CIColor.white,
        ])!.outputImage!.applyingGaussianBlur(sigma: feather)
        return sharp.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: around, kCIInputMaskImageKey: mask])
    }
}
