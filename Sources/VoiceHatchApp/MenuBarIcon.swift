import AppKit

/// The website's open hatch and waveform, simplified for a small macOS
/// status item. A template image adapts to both light and dark menu bars.
@MainActor
enum MenuBarIcon {
    static func idle(accessibilityDescription: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let hatch = NSBezierPath()
            hatch.lineWidth = 1.45
            hatch.lineCapStyle = .round
            hatch.lineJoinStyle = .round
            hatch.move(to: NSPoint(x: 13.1, y: 12.0))
            hatch.line(to: NSPoint(x: 13.1, y: 13.4))
            hatch.curve(to: NSPoint(x: 11.6, y: 15.0), controlPoint1: NSPoint(x: 13.1, y: 14.3), controlPoint2: NSPoint(x: 12.5, y: 15.0))
            hatch.line(to: NSPoint(x: 4.2, y: 15.0))
            hatch.curve(to: NSPoint(x: 2.7, y: 13.4), controlPoint1: NSPoint(x: 3.3, y: 15.0), controlPoint2: NSPoint(x: 2.7, y: 14.3))
            hatch.line(to: NSPoint(x: 2.7, y: 4.6))
            hatch.curve(to: NSPoint(x: 4.2, y: 3.0), controlPoint1: NSPoint(x: 2.7, y: 3.7), controlPoint2: NSPoint(x: 3.3, y: 3.0))
            hatch.line(to: NSPoint(x: 11.6, y: 3.0))
            hatch.curve(to: NSPoint(x: 13.1, y: 4.6), controlPoint1: NSPoint(x: 12.5, y: 3.0), controlPoint2: NSPoint(x: 13.1, y: 3.7))
            hatch.line(to: NSPoint(x: 13.1, y: 6.0))
            hatch.stroke()

            let waveform = NSBezierPath()
            waveform.lineWidth = 1.35
            waveform.lineCapStyle = .round
            let bars: [(CGFloat, CGFloat)] = [(5.5, 2.5), (8.0, 5.8), (10.5, 3.9), (13.0, 1.8), (15.5, 2.5)]
            for (x, height) in bars {
                waveform.move(to: NSPoint(x: x, y: 9 - height / 2))
                waveform.line(to: NSPoint(x: x, y: 9 + height / 2))
            }
            waveform.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}
