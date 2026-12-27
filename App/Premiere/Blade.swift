import SwiftUI

/// The cut from the app icon. The whole Premiere look borrows its angle.
enum Blade {
    static let angle = Angle.degrees(-32)
    /// Along the cut, up to the right.
    static let along = CGVector(dx: cos(angle.radians), dy: sin(angle.radians))
    /// Straight across the cut, down to the right.
    static let across = CGVector(dx: -sin(angle.radians), dy: cos(angle.radians))

    /// The play symbol with soft corners.
    static func play(_ center: CGPoint, _ radius: CGFloat) -> Path {
        let corner = radius * 0.3226
        let points: [CGPoint] = [0, 1, 2].map { index in
            let turn = Double(index) * 2 * .pi / 3
            return CGPoint(x: center.x + radius * cos(turn), y: center.y + radius * sin(turn))
        }
        func toward(_ from: CGPoint, _ to: CGPoint, _ distance: CGFloat) -> CGPoint {
            let length = hypot(to.x - from.x, to.y - from.y)
            return CGPoint(x: from.x + (to.x - from.x) * distance / length, y: from.y + (to.y - from.y) * distance / length)
        }
        var path = Path()
        for index in 0..<3 {
            let before = points[(index + 2) % 3], tip = points[index], after = points[(index + 1) % 3]
            let start = toward(tip, before, corner), end = toward(tip, after, corner)
            if index == 0 { path.move(to: start) } else { path.addLine(to: start) }
            path.addCurve(to: end, control1: toward(tip, start, corner * 0.42), control2: toward(tip, end, corner * 0.42))
        }
        path.closeSubpath()
        return path
    }

    /// Distance of the wide gap from the middle of a mark with this radius.
    static func gapCenter(_ radius: CGFloat) -> CGFloat { radius * 63 / 372 }

    /// Draws the mark. `gap` and `thin` run from closed (0) to the icon's own width (1).
    static func mark(in context: GraphicsContext, center: CGPoint, radius: CGFloat, fill: GraphicsContext.Shading, gap: CGFloat = 1, thin: CGFloat = 1) {
        let unit = radius / 372
        context.drawLayer { layer in
            layer.fill(play(center, radius), with: fill)
            layer.blendMode = .destinationOut
            layer.translateBy(x: center.x, y: center.y)
            layer.rotate(by: angle)
            for (middle, width) in [(63 * unit, 46 * unit * gap), (127 * unit, 18 * unit * thin)] where width > 0.05 {
                layer.fill(Path(CGRect(x: -radius * 2, y: middle - width / 2, width: radius * 4, height: width)), with: .color(.black))
            }
        }
    }
}

/// The app's mark at any size.
struct SlicedMark: View {
    var color = Color.white
    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) * 0.56
            Blade.mark(in: context, center: CGPoint(x: size.width / 2 - radius * 0.2, y: size.height / 2), radius: radius, fill: .color(color))
        }
        .accessibilityHidden(true)
    }
}

/// Waiting, in AniChill's own way: the cut travels through the play symbol.
struct SliceLoader: View {
    var size: CGFloat = 58
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(paused: still || (ProcessInfo.processInfo.arguments.contains("-uitest") && !ProcessInfo.processInfo.arguments.contains("-motion")))) { line in
            let time = line.date.timeIntervalSinceReferenceDate, turn = (time / 1.15).truncatingRemainder(dividingBy: 1)
            Canvas { context, area in
                let radius = min(area.width, area.height) * 0.5, center = CGPoint(x: area.width / 2 - radius * 0.14, y: area.height / 2)
                let eased = turn < 0.5 ? 4 * turn * turn * turn : 1 - pow(-2 * turn + 2, 3) / 2
                context.drawLayer { layer in
                    layer.fill(Blade.play(center, radius), with: .color(.white.opacity(0.28)))
                }
                // The part the blade has passed lights up.
                context.drawLayer { layer in
                    var side = Path()
                    let reach = radius * 3, edge = -radius * 1.1 + radius * 2.2 * eased
                    side.addRect(CGRect(x: -reach, y: -reach, width: reach * 2, height: reach + edge))
                    let turnPath = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: Blade.angle.radians)
                    layer.clip(to: side.applying(turnPath))
                    layer.fill(Blade.play(center, radius), with: .color(.white))
                }
                context.drawLayer { layer in
                    layer.clip(to: Blade.play(center, radius * 1.02))
                    layer.translateBy(x: center.x, y: center.y)
                    layer.rotate(by: Blade.angle)
                    layer.fill(Path(CGRect(x: -radius * 2, y: -radius * 1.1 + radius * 2.2 * eased - radius * 0.05, width: radius * 4, height: radius * 0.1)), with: .color(Theme.accent))
                }
            }
        }
        .frame(width: size, height: size).accessibilityLabel("Loading")
    }
}

/// A bar with both ends cut at the blade's angle.
struct SlantedBar: Shape {
    func path(in rect: CGRect) -> Path {
        let lean = min(rect.width / 2, rect.height * 0.62)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX + lean, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - lean, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
