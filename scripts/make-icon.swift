// Draws the app icon (the same mark as BrandMark in CabsKit): a 1024×1024 PNG for iOS, which rounds its corners
// itself, and macOS's sizes on Apple's Mac icon grid, a rounded square with room around it.
//   swift scripts/make-icon.swift Cabs/Assets.xcassets/AppIcon.appiconset
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func draw(side: Int, mac: Bool, to name: String) throws {
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue)!

    // Flip to a top-left origin, like the 24-unit drawing the mark is defined in.
    context.translateBy(x: 0, y: CGFloat(side))
    context.scaleBy(x: 1, y: -1)
    var square = CGFloat(side)
    if mac {
        // 824 of 1024 points, in the middle.
        square *= 824 / 1024
        let margin = (CGFloat(side) - square) / 2
        context.translateBy(x: margin, y: margin)
        let radius = square * 185.4 / 824
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: square, height: square), cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
    }
    context.setFillColor(CGColor(srgbRed: 0xF4 / 255, green: 0xA7 / 255, blue: 0x2A / 255, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: square, height: square))

    // The mark fills the middle 58%.
    let unit = square * 0.58 / 24
    context.translateBy(x: square * 0.21, y: square * 0.21 - 0.75 * unit)
    let ink = CGColor(srgbRed: 0x1A / 255, green: 0x12 / 255, blue: 0x03 / 255, alpha: 1)
    context.setStrokeColor(ink)
    context.setFillColor(ink)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineWidth(2.2 * unit)
    for (y, length) in [(6.0, 12.0), (12.0, 12.0), (18.0, 7.0)] {
        context.move(to: CGPoint(x: 4 * unit, y: y * unit))
        context.addLine(to: CGPoint(x: (4 + length) * unit, y: y * unit))
    }
    context.strokePath()
    context.setLineWidth(1.2 * unit)
    context.move(to: CGPoint(x: 15 * unit, y: 15.5 * unit))
    context.addLine(to: CGPoint(x: 20 * unit, y: 18.5 * unit))
    context.addLine(to: CGPoint(x: 15 * unit, y: 21.5 * unit))
    context.closePath()
    context.drawPath(using: .fillStroke)

    let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    try png.write(to: folder.appending(path: name))
}

try draw(side: 1024, mac: false, to: "icon-1024.png")
for side in [16, 32, 64, 128, 256, 512, 1024] {
    try draw(side: side, mac: true, to: "mac-\(side).png")
}
