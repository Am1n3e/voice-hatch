import AppKit
import CoreGraphics

// Render the same vector artwork at every native icon size.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let colorSpace = CGColorSpaceCreateDeviceRGB()
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
    CGColor(red: r, green: g, blue: b, alpha: 1)
}

func makeIcon(size: Int, filename: String) throws {
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: size * 4, space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    // Navy, rounded macOS app tile.
    let tile = CGPath(roundedRect: CGRect(x: 64, y: 64, width: 896, height: 896),
                      cornerWidth: 200, cornerHeight: 200, transform: nil)
    context.addPath(tile)
    context.setFillColor(color(0.075, 0.12, 0.17))
    context.fillPath()

    // An open hatch, with a small opening facing to the right.
    let hatch = CGMutablePath()
    hatch.move(to: CGPoint(x: 720, y: 650))
    hatch.addLine(to: CGPoint(x: 720, y: 718))
    hatch.addQuadCurve(to: CGPoint(x: 652, y: 786), control: CGPoint(x: 720, y: 786))
    hatch.addLine(to: CGPoint(x: 372, y: 786))
    hatch.addQuadCurve(to: CGPoint(x: 304, y: 718), control: CGPoint(x: 304, y: 786))
    hatch.addLine(to: CGPoint(x: 304, y: 306))
    hatch.addQuadCurve(to: CGPoint(x: 372, y: 238), control: CGPoint(x: 304, y: 238))
    hatch.addLine(to: CGPoint(x: 652, y: 238))
    hatch.addQuadCurve(to: CGPoint(x: 720, y: 306), control: CGPoint(x: 720, y: 238))
    hatch.addLine(to: CGPoint(x: 720, y: 374))
    context.addPath(hatch)
    context.setStrokeColor(color(0.92, 0.95, 0.97))
    context.setLineWidth(58)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()

    // Speech travels through the hatch. Rounded bars stay legible at small sizes.
    context.setStrokeColor(color(0.32, 0.88, 0.77))
    context.setLineWidth(48)
    for (x, height) in [(420.0, 92.0), (512.0, 236.0), (604.0, 142.0), (696.0, 64.0), (788.0, 92.0)] {
        context.move(to: CGPoint(x: x, y: 512 - height / 2))
        context.addLine(to: CGPoint(x: x, y: 512 + height / 2))
        context.strokePath()
    }

    guard let image = context.makeImage(),
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try data.write(to: directory.appendingPathComponent(filename))
}

for size in [16, 32, 128, 256, 512] {
    try makeIcon(size: size, filename: "icon_\(size)x\(size).png")
    try makeIcon(size: size * 2, filename: "icon_\(size)x\(size)@2x.png")
}
