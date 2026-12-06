import AppKit

/// Keep the recording badge separate from the template image so macOS can
/// tint the logo and question count without turning the red dot monochrome.
@MainActor
final class RecordingDot: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

/// The website's open hatch and waveform, simplified for a small macOS
/// status item. A template image adapts to both light and dark menu bars.
@MainActor
enum MenuBarIcon {
    /// Draw the count as a compact subscript within the template image so
    /// AppKit doesn't add a separate full-height status-item title.
    static func withPendingCount(_ base: NSImage, count: Int, accessibilityDescription: String) -> NSImage {
        guard count > 0 else { return base }
        let label = String(count) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: NSColor.black,
        ]
        let labelSize = label.size(withAttributes: attributes)
        let iconSize: CGFloat = 18
        let countX: CGFloat = 17
        let size = NSSize(width: countX + ceil(labelSize.width) + 1, height: iconSize)
        let image = NSImage(size: size, flipped: false) { _ in
            let scale = min(1, iconSize / max(base.size.width, base.size.height))
            let width = base.size.width * scale, height = base.size.height * scale
            base.draw(in: NSRect(x: (iconSize - width) / 2, y: (iconSize - height) / 2,
                                 width: width, height: height),
                      from: .zero, operation: .sourceOver, fraction: 1)
            label.draw(at: NSPoint(x: countX, y: 0), withAttributes: attributes)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }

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
