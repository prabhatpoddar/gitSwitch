import AppKit
import SwiftUI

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

/// Renders crisp, resolution-independent brand icons for GitHub, GitLab, and Bitbucket.
struct ProviderIconView: View {
    let provider: GitProvider
    var size: CGFloat = 28

    var body: some View {
        switch provider {
        case .github:
            githubMark
                .frame(width: size, height: size)
        case .gitlab:
            gitlabMark
                .frame(width: size, height: size)
        case .bitbucket:
            bitbucketMark
                .frame(width: size, height: size)
        }
    }

    private var githubMark: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height

            var path = Path()
            path.addEllipse(in: CGRect(x: w * 0.06, y: h * 0.06, width: w * 0.88, height: h * 0.88))

            // Octocat head & ears cutout (top-down SwiftUI coordinates)
            var head = Path()
            head.move(to: CGPoint(x: w * 0.34, y: h * 0.88))
            head.addCurve(
                to: CGPoint(x: w * 0.34, y: h * 0.65),
                control1: CGPoint(x: w * 0.34, y: h * 0.77),
                control2: CGPoint(x: w * 0.28, y: h * 0.71)
            )
            head.addCurve(
                to: CGPoint(x: w * 0.24, y: h * 0.44),
                control1: CGPoint(x: w * 0.22, y: h * 0.60),
                control2: CGPoint(x: w * 0.21, y: h * 0.51)
            )
            head.addLine(to: CGPoint(x: w * 0.26, y: h * 0.26))
            head.addCurve(
                to: CGPoint(x: w * 0.40, y: h * 0.32),
                control1: CGPoint(x: w * 0.31, y: h * 0.27),
                control2: CGPoint(x: w * 0.36, y: h * 0.29)
            )
            head.addCurve(
                to: CGPoint(x: w * 0.60, y: h * 0.32),
                control1: CGPoint(x: w * 0.46, y: h * 0.30),
                control2: CGPoint(x: w * 0.54, y: h * 0.30)
            )
            head.addCurve(
                to: CGPoint(x: w * 0.74, y: h * 0.26),
                control1: CGPoint(x: w * 0.64, y: h * 0.29),
                control2: CGPoint(x: w * 0.69, y: h * 0.27)
            )
            head.addLine(to: CGPoint(x: w * 0.76, y: h * 0.44))
            head.addCurve(
                to: CGPoint(x: w * 0.66, y: h * 0.65),
                control1: CGPoint(x: w * 0.79, y: h * 0.51),
                control2: CGPoint(x: w * 0.78, y: h * 0.60)
            )
            head.addCurve(
                to: CGPoint(x: w * 0.66, y: h * 0.88),
                control1: CGPoint(x: w * 0.72, y: h * 0.71),
                control2: CGPoint(x: w * 0.66, y: h * 0.77)
            )
            head.closeSubpath()

            path.addPath(head)
            context.fill(path, with: .foreground, style: FillStyle(eoFill: true))
        }
        .foregroundStyle(.primary)
    }

    private var gitlabMark: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let p = { (x: CGFloat, y: CGFloat) in CGPoint(x: w * x, y: h * y) }

            // Center crimson triangle
            var center = Path()
            center.move(to: p(0.50, 0.92))
            center.addLine(to: p(0.32, 0.39))
            center.addLine(to: p(0.68, 0.39))
            center.closeSubpath()
            context.fill(center, with: .color(Color(red: 0.89, green: 0.26, blue: 0.16)))

            // Left ear
            var leftEar = Path()
            leftEar.move(to: p(0.32, 0.39))
            leftEar.addLine(to: p(0.21, 0.10))
            leftEar.addLine(to: p(0.12, 0.39))
            leftEar.closeSubpath()
            context.fill(leftEar, with: .color(Color(red: 0.89, green: 0.26, blue: 0.16)))

            // Right ear
            var rightEar = Path()
            rightEar.move(to: p(0.68, 0.39))
            rightEar.addLine(to: p(0.79, 0.10))
            rightEar.addLine(to: p(0.88, 0.39))
            rightEar.closeSubpath()
            context.fill(rightEar, with: .color(Color(red: 0.89, green: 0.26, blue: 0.16)))

            // Left inner cheek
            var leftCheek = Path()
            leftCheek.move(to: p(0.50, 0.92))
            leftCheek.addLine(to: p(0.32, 0.39))
            leftCheek.addLine(to: p(0.12, 0.39))
            leftCheek.closeSubpath()
            context.fill(leftCheek, with: .color(Color(red: 0.99, green: 0.43, blue: 0.15)))

            // Right inner cheek
            var rightCheek = Path()
            rightCheek.move(to: p(0.50, 0.92))
            rightCheek.addLine(to: p(0.68, 0.39))
            rightCheek.addLine(to: p(0.88, 0.39))
            rightCheek.closeSubpath()
            context.fill(rightCheek, with: .color(Color(red: 0.99, green: 0.43, blue: 0.15)))

            // Left outer flare
            var leftFlare = Path()
            leftFlare.move(to: p(0.50, 0.92))
            leftFlare.addLine(to: p(0.12, 0.39))
            leftFlare.addLine(to: p(0.06, 0.57))
            leftFlare.closeSubpath()
            context.fill(leftFlare, with: .color(Color(red: 0.99, green: 0.64, blue: 0.15)))

            // Right outer flare
            var rightFlare = Path()
            rightFlare.move(to: p(0.50, 0.92))
            rightFlare.addLine(to: p(0.88, 0.39))
            rightFlare.addLine(to: p(0.94, 0.57))
            rightFlare.closeSubpath()
            context.fill(rightFlare, with: .color(Color(red: 0.99, green: 0.64, blue: 0.15)))
        }
    }

    private var bitbucketMark: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let p = { (x: CGFloat, y: CGFloat) in CGPoint(x: w * x, y: h * y) }

            var outer = Path()
            outer.move(to: p(0.08, 0.12))
            outer.addLine(to: p(0.92, 0.12))
            outer.addLine(to: p(0.79, 0.88))
            outer.addLine(to: p(0.21, 0.88))
            outer.closeSubpath()

            var inner = Path()
            inner.move(to: p(0.36, 0.38))
            inner.addLine(to: p(0.64, 0.38))
            inner.addLine(to: p(0.59, 0.64))
            inner.addLine(to: p(0.41, 0.64))
            inner.closeSubpath()

            outer.addPath(inner)
            context.fill(
                outer,
                with: .color(Color(red: 0.15, green: 0.52, blue: 1.0)),
                style: FillStyle(eoFill: true)
            )
        }
    }
}
