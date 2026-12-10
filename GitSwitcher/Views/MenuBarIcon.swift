import AppKit

/// Renders a crisp, resolution-independent GitHub-style template icon for the macOS menu bar.
enum MenuBarIcon {
    static func makeTemplateImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.setFill()
            NSColor.labelColor.setStroke()

            // Outer badge circle (cutout style)
            let badgeRect = rect.insetBy(dx: 1.5, dy: 1.5)
            let outer = NSBezierPath(ovalIn: badgeRect)

            // Minimal octocat-inspired head & ears silhouette inside the circle
            let w = rect.width
            let h = rect.height

            let head = NSBezierPath()
            // Start bottom-left neck
            head.move(to: NSPoint(x: w * 0.34, y: h * 0.14))
            // Left shoulder / body curve
            head.curve(
                to: NSPoint(x: w * 0.34, y: h * 0.36),
                controlPoint1: NSPoint(x: w * 0.34, y: h * 0.24),
                controlPoint2: NSPoint(x: w * 0.28, y: h * 0.30)
            )
            // Left cheek up to left ear
            head.curve(
                to: NSPoint(x: w * 0.24, y: h * 0.56),
                controlPoint1: NSPoint(x: w * 0.22, y: h * 0.40),
                controlPoint2: NSPoint(x: w * 0.21, y: h * 0.49)
            )
            // Left ear tip
            head.line(to: NSPoint(x: w * 0.26, y: h * 0.74))
            head.curve(
                to: NSPoint(x: w * 0.40, y: h * 0.68),
                controlPoint1: NSPoint(x: w * 0.31, y: h * 0.73),
                controlPoint2: NSPoint(x: w * 0.36, y: h * 0.71)
            )
            // Top of head across to right ear base
            head.curve(
                to: NSPoint(x: w * 0.60, y: h * 0.68),
                controlPoint1: NSPoint(x: w * 0.46, y: h * 0.70),
                controlPoint2: NSPoint(x: w * 0.54, y: h * 0.70)
            )
            // Right ear tip
            head.curve(
                to: NSPoint(x: w * 0.74, y: h * 0.74),
                controlPoint1: NSPoint(x: w * 0.64, y: h * 0.71),
                controlPoint2: NSPoint(x: w * 0.69, y: h * 0.73)
            )
            head.line(to: NSPoint(x: w * 0.76, y: h * 0.56))
            // Right cheek down to right neck
            head.curve(
                to: NSPoint(x: w * 0.66, y: h * 0.36),
                controlPoint1: NSPoint(x: w * 0.79, y: h * 0.49),
                controlPoint2: NSPoint(x: w * 0.78, y: h * 0.40)
            )
            head.curve(
                to: NSPoint(x: w * 0.66, y: h * 0.14),
                controlPoint1: NSPoint(x: w * 0.72, y: h * 0.30),
                controlPoint2: NSPoint(x: w * 0.66, y: h * 0.24)
            )
            head.close()

            // Combine outer circle and inner silhouette with even-odd winding for crisp template look
            outer.append(head)
            outer.windingRule = .evenOdd
            outer.fill()

            return true
        }
        image.isTemplate = true
        return image
    }
}
