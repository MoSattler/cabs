// Covers for the screenshot server's sample books and podcasts, as 1000×1000 JPEGs named as in
// scripts/screenshot-server.py.
//   swift scripts/screenshot-covers.swift <output folder>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let side: CGFloat = 1000

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

enum Motif { case none, waves, rings, arcs, sine, road, sun, rule }

struct Cover {
    let file: String, title: String, byline: String
    let bg: UInt32, ink: UInt32
    let titleFont: String, titleSize: CGFloat
    let bylineFont: String
    let motif: Motif
    var kern: CGFloat = 0
}

let covers: [Cover] = [
    Cover(file: "pride", title: "Pride and\nPrejudice", byline: "JANE AUSTEN", bg: 0xC9D6C1, ink: 0x1C2A1E, titleFont: "Didot-Bold", titleSize: 150, bylineFont: "GillSans-SemiBold", motif: .rule),
    Cover(file: "moby", title: "Moby-Dick", byline: "HERMAN MELVILLE", bg: 0x1F4E79, ink: 0xE8F1FA, titleFont: "Baskerville-SemiBold", titleSize: 170, bylineFont: "GillSans-SemiBold", motif: .waves),
    Cover(file: "frankenstein", title: "Franken-\nstein", byline: "MARY SHELLEY", bg: 0x2A0F08, ink: 0xF28B82, titleFont: "Didot-Bold", titleSize: 175, bylineFont: "GillSans-SemiBold", motif: .rule),
    Cover(file: "timemachine", title: "The Time\nMachine", byline: "H. G. WELLS", bg: 0x6B4E71, ink: 0xF2E9DC, titleFont: "Futura-Bold", titleSize: 140, bylineFont: "Futura-Medium", motif: .rings),
    Cover(file: "scarlet", title: "A Study\nin Scarlet", byline: "ARTHUR CONAN DOYLE", bg: 0x8C1C13, ink: 0xF4E3C1, titleFont: "Baskerville-SemiBold", titleSize: 150, bylineFont: "GillSans-SemiBold", motif: .rule),
    Cover(file: "dracula", title: "Dracula", byline: "BRAM STOKER", bg: 0x16181C, ink: 0xE6DCCB, titleFont: "Didot-Bold", titleSize: 190, bylineFont: "GillSans-SemiBold", motif: .sun),
    Cover(file: "gatsby", title: "The Great\nGatsby", byline: "F. SCOTT FITZGERALD", bg: 0x0E3B43, ink: 0xD9B26F, titleFont: "Futura-Bold", titleSize: 140, bylineFont: "Futura-Medium", motif: .rings),
    Cover(file: "middlemarch", title: "Middle-\nmarch", byline: "GEORGE ELIOT", bg: 0xE8DCC2, ink: 0x3D2B1F, titleFont: "Baskerville-SemiBold", titleSize: 175, bylineFont: "GillSans-SemiBold", motif: .rule),
    // Podcasts
    Cover(file: "fieldnotes", title: "Field\nNotes\nRadio", byline: "EDGES OF THE MAP", bg: 0xE07A5F, ink: 0x2A0F08, titleFont: "AvenirNext-Heavy", titleSize: 150, bylineFont: "AvenirNext-DemiBold", motif: .arcs, kern: -3),
    Cover(file: "signal", title: "Signal\nand Noise", byline: "THE SCIENCE OF SOUND", bg: 0x3D405B, ink: 0xF2CC8F, titleFont: "AvenirNext-Heavy", titleSize: 140, bylineFont: "AvenirNext-DemiBold", motif: .sine, kern: -3),
    Cover(file: "commute", title: "The Long\nCommute", byline: "ONE TRAIN, EVERY WEEK", bg: 0x81B29A, ink: 0x13261C, titleFont: "AvenirNext-Heavy", titleSize: 140, bylineFont: "AvenirNext-DemiBold", motif: .road, kern: -3),
    Cover(file: "smallmachines", title: "Small\nMachines", byline: "HOW THINGS WORK", bg: 0xF2CC8F, ink: 0x3D405B, titleFont: "AvenirNext-Heavy", titleSize: 150, bylineFont: "AvenirNext-DemiBold", motif: .sun, kern: -3),
]

func draw(_ cover: Cover) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    let cg = context.cgContext
    color(cover.bg).setFill()
    NSRect(x: 0, y: 0, width: side, height: side).fill()

    let ink = color(cover.ink)
    let margin: CGFloat = 80
    ink.withAlphaComponent(0.9).setStroke()

    // Motif, in the upper part of the cover (origin bottom-left).
    switch cover.motif {
    case .none: break
    case .rule:
        let path = NSBezierPath()
        path.move(to: NSPoint(x: margin, y: side - 170))
        path.line(to: NSPoint(x: margin + 120, y: side - 170))
        path.lineWidth = 8
        path.stroke()
    case .waves:
        for row in 0..<3 {
            let path = NSBezierPath()
            let y = side - 260 - CGFloat(row) * 60
            path.move(to: NSPoint(x: 0, y: y))
            var x: CGFloat = 0
            while x < side {
                path.curve(to: NSPoint(x: x + 125, y: y), controlPoint1: NSPoint(x: x + 30, y: y + 40), controlPoint2: NSPoint(x: x + 95, y: y + 40))
                x += 125
            }
            path.lineWidth = 10
            ink.withAlphaComponent(0.35 + 0.2 * CGFloat(row)).setStroke()
            path.stroke()
        }
    case .rings:
        for index in 0..<5 {
            let radius = 90 + CGFloat(index) * 70
            let path = NSBezierPath(ovalIn: NSRect(x: side - 160 - radius, y: side - 160 - radius, width: radius * 2, height: radius * 2))
            path.lineWidth = 9
            ink.withAlphaComponent(0.65 - 0.1 * CGFloat(index)).setStroke()
            path.stroke()
        }
    case .arcs:
        for index in 0..<4 {
            let radius = 70 + CGFloat(index) * 75
            let path = NSBezierPath()
            path.appendArc(withCenter: NSPoint(x: side - 190, y: side - 330), radius: radius, startAngle: 200, endAngle: 340, clockwise: true)
            path.lineWidth = 22
            path.lineCapStyle = .round
            ink.setStroke()
            path.stroke()
        }
        ink.setFill()
        NSBezierPath(ovalIn: NSRect(x: side - 220, y: side - 360, width: 60, height: 60)).fill()
    case .sine:
        let path = NSBezierPath()
        let mid = side - 250
        path.move(to: NSPoint(x: 0, y: mid))
        var x: CGFloat = 0
        while x <= side {
            path.line(to: NSPoint(x: x, y: mid + 90 * sin(x / 70) * (1 - x / (side * 1.4))))
            x += 4
        }
        path.lineWidth = 14
        path.lineCapStyle = .round
        ink.setStroke()
        path.stroke()
        var seed: UInt32 = 7
        for _ in 0..<70 {
            seed = seed &* 1_103_515_245 &+ 12345
            let px = CGFloat(seed % 1000)
            seed = seed &* 1_103_515_245 &+ 12345
            let py = mid - 150 + CGFloat(seed % 300)
            ink.withAlphaComponent(0.45).setFill()
            NSBezierPath(ovalIn: NSRect(x: px, y: py, width: 10, height: 10)).fill()
        }
    case .road:
        ink.setFill()
        for index in 0..<6 {
            let x = margin + CGFloat(index) * 150
            NSBezierPath(roundedRect: NSRect(x: x, y: side - 200, width: 100, height: 22), xRadius: 11, yRadius: 11).fill()
        }
        NSBezierPath(ovalIn: NSRect(x: side - 230, y: side - 330, width: 90, height: 90)).fill()
    case .sun:
        ink.setFill()
        let radius: CGFloat = cover.file == "dracula" ? 120 : 150
        let center = NSPoint(x: side - margin - radius, y: side - margin - radius - (cover.file == "smallmachines" ? 110 : 60))
        if cover.file == "dracula" {
            color(0xB3261E).setFill()
        }
        NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
        if cover.file == "smallmachines" {
            color(cover.bg).setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - 55, y: center.y - 55, width: 110, height: 110)).fill()
            ink.setFill()
            for index in 0..<8 {
                let angle = CGFloat(index) * .pi / 4
                cg.saveGState()
                cg.translateBy(x: center.x, y: center.y)
                cg.rotate(by: angle)
                NSBezierPath(rect: NSRect(x: radius - 10, y: -26, width: 50, height: 52)).fill()
                cg.restoreGState()
            }
        }
    }

    // Byline, top left.
    let byline = NSAttributedString(string: cover.byline, attributes: [
        .font: NSFont(name: cover.bylineFont, size: 40) ?? .systemFont(ofSize: 40, weight: .semibold),
        .foregroundColor: ink,
        .kern: 4,
    ])
    byline.draw(at: NSPoint(x: margin, y: side - margin - 44))

    // Title, bottom left.
    let style = NSMutableParagraphStyle()
    style.lineHeightMultiple = 0.88
    let title = NSAttributedString(string: cover.title, attributes: [
        .font: NSFont(name: cover.titleFont, size: cover.titleSize) ?? .boldSystemFont(ofSize: cover.titleSize),
        .foregroundColor: ink,
        .paragraphStyle: style,
        .kern: cover.kern,
    ])
    let width = side - margin * 2
    let bounds = title.boundingRect(with: NSSize(width: width, height: side), options: [.usesLineFragmentOrigin, .usesFontLeading])
    title.draw(with: NSRect(x: margin, y: margin - 10, width: width, height: ceil(bounds.height)), options: [.usesLineFragmentOrigin, .usesFontLeading])

    NSGraphicsContext.restoreGraphicsState()
    let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!
    try jpg.write(to: out.appendingPathComponent(cover.file + ".jpg"))
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for cover in covers { try draw(cover) }
print("wrote \(covers.count) covers")
