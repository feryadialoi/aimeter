import AppKit

/// Menu bar icon: a ring meter filled to the highest usage across all tools.
/// It is a template image, so macOS tints it for light and dark menu bars.
enum MenuIcon {
    static func image(used: Double?) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let center = NSPoint(x: 9, y: 9)
            let radius: CGFloat = 6.6
            let width: CGFloat = 2.4

            // Track: the full ring, faint.
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = width
            NSColor.black.withAlphaComponent(0.3).setStroke()
            track.stroke()

            // Fill: clockwise from 12 o'clock. A small minimum keeps the cap visible at 0%.
            let fraction = min(1, max(0.04, used ?? 0))
            let fill = NSBezierPath()
            fill.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
            fill.lineWidth = width
            fill.lineCapStyle = .round
            NSColor.black.setStroke()
            fill.stroke()

            // Hub: a solid dot, so the icon reads as a meter rather than a loading spinner.
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 9 - 1.8, y: 9 - 1.8, width: 3.6, height: 3.6)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
