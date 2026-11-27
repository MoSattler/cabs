import SwiftUI

/// The Cabs mark: a queue with a play head, in the current foreground colour. The app icon
/// (scripts/make-icon.swift) draws the same shape.
struct BrandMark: View {
    var body: some View {
        Canvas { context, size in
            let unit = size.width / 24
            var lines = Path()
            for (y, length) in [(6.0, 12.0), (12.0, 12.0), (18.0, 7.0)] {
                lines.move(to: CGPoint(x: 4 * unit, y: y * unit))
                lines.addLine(to: CGPoint(x: (4 + length) * unit, y: y * unit))
            }
            context.stroke(lines, with: .foreground, style: StrokeStyle(lineWidth: 2.2 * unit, lineCap: .round))

            var play = Path()
            play.move(to: CGPoint(x: 15 * unit, y: 15.5 * unit))
            play.addLine(to: CGPoint(x: 20 * unit, y: 18.5 * unit))
            play.addLine(to: CGPoint(x: 15 * unit, y: 21.5 * unit))
            play.closeSubpath()
            context.fill(play, with: .foreground)
            context.stroke(play, with: .foreground, style: StrokeStyle(lineWidth: 1.2 * unit, lineJoin: .round))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
