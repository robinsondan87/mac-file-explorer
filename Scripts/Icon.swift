// Run `swift Scripts/Icon.swift` from the project root to rebuild Resources/Explorer.icns.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: rgb, components: [CGFloat(hex >> 16) / 255, CGFloat(hex >> 8 & 255) / 255,
                                          CGFloat(hex & 255) / 255, alpha])!
}

func render(_ pixels: Int) -> CGImage {
    let size = max(256, pixels)
    let scale = CGFloat(size) / 1024
    func bitmap(_ n: Int) -> CGContext {
        CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: rgb,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    let c = bitmap(size)
    c.translateBy(x: 0, y: CGFloat(size))
    c.scaleBy(x: scale, y: -scale)
    func rectangle(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }
    func gradient(_ path: CGPath, _ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!,
                             start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    func edge(_ path: CGPath, _ hex: Int, _ alpha: CGFloat, _ width: CGFloat) {
        c.setStrokeColor(color(hex, alpha))
        c.setLineWidth(width)
        c.addPath(path)
        c.strokePath()
    }
    func shadow(_ path: CGPath, _ tint: CGColor, offset: CGFloat, blur: CGFloat) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -offset * scale), blur: blur * scale, color: tint)
        c.setFillColor(tint.copy(alpha: 1)!)
        c.addPath(path)
        c.fillPath()
        c.restoreGState()
    }

    // A continuous rounded square with a cool, soft enamel finish.
    let base = CGMutablePath()
    base.move(to: CGPoint(x: 512, y: 100))
    for quarter in 0..<4 {
        let rotation = CGAffineTransform(translationX: 512, y: 512)
            .rotated(by: .pi / 2 * CGFloat(quarter)).translatedBy(x: -512, y: -512)
        base.addLine(to: CGPoint(x: 635, y: 100), transform: rotation)
        base.addCurve(to: CGPoint(x: 860, y: 164), control1: CGPoint(x: 749, y: 100),
                      control2: CGPoint(x: 805, y: 109), transform: rotation)
        base.addCurve(to: CGPoint(x: 924, y: 389), control1: CGPoint(x: 915, y: 219),
                      control2: CGPoint(x: 924, y: 275), transform: rotation)
    }
    base.closeSubpath()
    shadow(base, color(0x001c45, 0.23), offset: 15, blur: 26)
    gradient(base, [color(0xffffff), color(0xf3f9ff), color(0xe3f1ff), color(0xbfd7f2)],
             CGPoint(x: 540, y: 100), CGPoint(x: 560, y: 940))
    edge(base, 0x7192b2, 0.25, 2)
    c.saveGState()
    c.addPath(base)
    c.clip()
    edge(base, 0xffffff, 0.75, 10)

    let back = CGMutablePath()
    back.move(to: CGPoint(x: 178, y: 674))
    back.addLine(to: CGPoint(x: 178, y: 296))
    back.addQuadCurve(to: CGPoint(x: 244, y: 230), control: CGPoint(x: 178, y: 230))
    back.addLine(to: CGPoint(x: 384, y: 230))
    back.addCurve(to: CGPoint(x: 493, y: 288), control1: CGPoint(x: 436, y: 230), control2: CGPoint(x: 442, y: 288))
    back.addLine(to: CGPoint(x: 780, y: 288))
    back.addQuadCurve(to: CGPoint(x: 846, y: 354), control: CGPoint(x: 846, y: 288))
    back.addLine(to: CGPoint(x: 846, y: 674))
    back.closeSubpath()
    shadow(back, color(0x713500, 0.18), offset: 14, blur: 22)
    gradient(back, [color(0xffb018), color(0xed8200), color(0xcc5700)],
             CGPoint(x: 220, y: 226), CGPoint(x: 273, y: 452))
    edge(back, 0xe07b05, 0.34, 2)

    // Layered paper with a thin cool edge and a warm reflection from the front cover.
    if pixels >= 48 {
        let leaf = rectangle(228, 316, 570, 318, 30)
        shadow(leaf, color(0x762f06, 0.4), offset: 3, blur: 11)
        gradient(leaf, [color(0xfff8e9), color(0xf6bf68)], CGPoint(x: 270, y: 318), CGPoint(x: 270, y: 380))
    }
    let paper = rectangle(203, pixels >= 48 ? 339 : 318, 618, 310, 34)
    shadow(paper, color(0x783400, 0.48), offset: 2, blur: 18)
    gradient(paper, [color(0xffffff), color(0xf7fbff), color(0xf5dfb0)], CGPoint(x: 512, y: 340), CGPoint(x: 512, y: 432))
    edge(paper, 0xffffff, 0.82, 3)

    // The higher right shoulder exposes both leaves and the projecting rear tab.
    let front = CGMutablePath()
    front.move(to: CGPoint(x: 164, y: 492))
    front.addQuadCurve(to: CGPoint(x: 226, y: 430), control: CGPoint(x: 164, y: 430))
    front.addLine(to: CGPoint(x: 454, y: 430))
    front.addCurve(to: CGPoint(x: 556, y: 376), control1: CGPoint(x: 500, y: 430), control2: CGPoint(x: 507, y: 376))
    front.addLine(to: CGPoint(x: 798, y: 376))
    front.addQuadCurve(to: CGPoint(x: 860, y: 438), control: CGPoint(x: 860, y: 376))
    front.addLine(to: CGPoint(x: 850, y: 705))
    front.addQuadCurve(to: CGPoint(x: 768, y: 785), control: CGPoint(x: 848, y: 785))
    front.addLine(to: CGPoint(x: 256, y: 785))
    front.addQuadCurve(to: CGPoint(x: 174, y: 705), control: CGPoint(x: 176, y: 785))
    front.closeSubpath()
    shadow(front, color(0x25334b, 0.28), offset: 29, blur: 34)
    shadow(front, color(0x814900, 0.28), offset: 9, blur: 13)
    gradient(front, [color(0xffec8c), color(0xffcf32), color(0xffb300), color(0xe59000)],
             CGPoint(x: 432, y: 400), CGPoint(x: 562, y: 897))
    c.saveGState()
    c.addPath(front)
    c.clip()
    let glow = CGGradient(colorsSpace: rgb, colors: [color(0xfff5a6, 0.72), color(0xffda46, 0)] as CFArray, locations: nil)!
    c.drawRadialGradient(glow, startCenter: CGPoint(x: 256, y: 440), startRadius: 0,
                         endCenter: CGPoint(x: 256, y: 440), endRadius: 516, options: [])
    edge(front, 0xa55100, 0.22, 14)
    var lipShift = CGAffineTransform(translationX: 0, y: 5)
    let lip = front.copy(using: &lipShift)!
    edge(lip, 0xfffbc9, 0.77, 9)
    c.restoreGState()
    edge(front, 0xffae08, 0.6, 2)

    // Polished blue grip, set into a softly shaded recess.
    let width: CGFloat = pixels < 48 ? 324 : 300
    let height: CGFloat = pixels < 48 ? 86 : 64
    let grip = rectangle(512 - width / 2, 622 - height / 2, width, height, height / 2)
    shadow(grip, color(0x8d4500, 0.47), offset: 8, blur: 14)
    gradient(grip, [color(0x32c5ff), color(0x018af7), color(0x004dc6)],
             CGPoint(x: 494, y: 588), CGPoint(x: 504, y: 653))
    c.saveGState()
    c.addPath(grip)
    c.clip()
    edge(grip, 0x004395, 0.62, 5)
    var shift = CGAffineTransform(translationX: 0, y: 4)
    edge(grip.copy(using: &shift)!, 0xe2fcff, 0.6, 3)
    c.restoreGState()
    c.restoreGState()

    if size == pixels { return c.makeImage()! }
    let result = bitmap(pixels)
    result.interpolationQuality = .high
    result.draw(c.makeImage()!, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return result.makeImage()!
}

let manager = FileManager.default
let set = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iconset")
try manager.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? manager.removeItem(at: set) }
for points in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let filename = "icon_\(points)x\(points)" + (scale == 1 ? "" : "@2x") + ".png"
        let png = CGImageDestinationCreateWithURL(set.appendingPathComponent(filename) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(png, render(points * scale), nil)
        precondition(CGImageDestinationFinalize(png))
    }
}
let converter = Process()
converter.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
converter.arguments = ["-c", "icns", "-o", "Resources/Explorer.icns", set.path]
try converter.run()
converter.waitUntilExit()
precondition(converter.terminationStatus == 0)
