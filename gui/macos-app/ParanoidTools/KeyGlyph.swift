// Menu bar mark: the app-icon key (square bow with a ">" prompt, short shaft, two teeth) as a
// template image, so macOS tints it for light and dark menu bars. The generic SF lock blended in
// with every other app's lock. The vault state is told by the drawing itself, not by color:
// closed — solid key; open — outline key; no vault — outline key struck through.
import AppKit

enum KeyGlyph {
    enum Style { case solid, outline, struck }

    // 26×14 pt: the height of a menu bar symbol, wide enough for the key to read as a key.
    static func image(_ style: Style) -> NSImage {
        let img = NSImage(size: NSSize(width: 26, height: 14), flipped: false) { _ in
            draw(style)
            return true
        }
        img.isTemplate = true
        return img
    }

    private static func bow() -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: 12.5, y: 0.5, width: 13, height: 13), xRadius: 2.5, yRadius: 2.5)
    }

    private static func shaftAndTeeth() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 12.5, y: 8.75))
        p.line(to: NSPoint(x: 2.25, y: 8.75))
        p.line(to: NSPoint(x: 0.5, y: 7))
        p.line(to: NSPoint(x: 2.25, y: 5.25))
        p.line(to: NSPoint(x: 3.5, y: 5.25))
        p.line(to: NSPoint(x: 3.5, y: 2))           // first tooth
        p.line(to: NSPoint(x: 5.5, y: 2))
        p.line(to: NSPoint(x: 5.5, y: 5.25))
        p.line(to: NSPoint(x: 7, y: 5.25))
        p.line(to: NSPoint(x: 7, y: 3))             // second, shorter tooth
        p.line(to: NSPoint(x: 9, y: 3))
        p.line(to: NSPoint(x: 9, y: 5.25))
        p.line(to: NSPoint(x: 12.5, y: 5.25))
        p.close()
        return p
    }

    private static func prompt() -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 16.5, y: 10))
        p.line(to: NSPoint(x: 20.5, y: 7))
        p.line(to: NSPoint(x: 16.5, y: 4))
        p.lineWidth = 1.75
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        return p
    }

    private static func draw(_ style: Style) {
        guard let ctx = NSGraphicsContext.current else { return }
        NSColor.black.set()
        switch style {
        case .solid:
            bow().fill(); shaftAndTeeth().fill()
            // The prompt is cut out of the solid bow (template images use alpha only).
            ctx.compositingOperation = .destinationOut
            prompt().stroke()
            ctx.compositingOperation = .sourceOver
        case .outline, .struck:
            for p in [bow(), shaftAndTeeth()] {
                p.lineWidth = 1.25; p.lineJoinStyle = .round; p.stroke()
            }
            prompt().stroke()
            if style == .struck {
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 3, y: 13)); slash.line(to: NSPoint(x: 23, y: 1))
                slash.lineCapStyle = .round
                // A gap around the strike keeps it legible against the key's own lines.
                ctx.compositingOperation = .destinationOut
                slash.lineWidth = 3.5; slash.stroke()
                ctx.compositingOperation = .sourceOver
                slash.lineWidth = 1.5; slash.stroke()
            }
        }
    }
}
