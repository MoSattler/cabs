// Draws the app icon (the same mark as BrandMark in CabsKit) as a 1024×1024 PNG.
//   swift scripts/make-icon.swift Cabs/Assets.xcassets/AppIcon.appiconset/icon-1024.png
import AppKit

let side = 1024
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

// Flip to a top-left origin, like the 24-unit drawing the mark is defined in.
context.translateBy(x: 0, y: CGFloat(side))
context.scaleBy(x: 1, y: -1)
context.setFillColor(CGColor(srgbRed: 0xF4 / 255, green: 0xA7 / 255, blue: 0x2A / 255, alpha: 1))
context.fill(CGRect(x: 0, y: 0, width: side, height: side))

// The mark fills the middle 58%.
let unit = CGFloat(side) * 0.58 / 24
context.translateBy(x: CGFloat(side) * 0.21, y: CGFloat(side) * 0.21 - 0.75 * unit)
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
try png.write(to: output)
