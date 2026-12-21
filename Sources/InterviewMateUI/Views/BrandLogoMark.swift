import SwiftUI

/// Razor-sharp SwiftUI vector brand mark matching `site/assets/logo.svg`:
/// obsidian rounded tile + faceted frosted-glass prism "M" + emerald stealth indicator dot.
public struct BrandLogoMark: View {
    public var size: CGFloat = 28

    public init(size: CGFloat = 28) {
        self.size = size
    }

    public var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let scale = s / 64.0
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * scale, y: y * scale)
            }
            func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
                var p = Path()
                guard let first = points.first else { return p }
                p.move(to: pt(first.0, first.1))
                for item in points.dropFirst() {
                    p.addLine(to: pt(item.0, item.1))
                }
                p.closeSubpath()
                return p
            }

            // Obsidian continuous tile background
            let tileRect = CGRect(x: 2 * scale, y: 2 * scale, width: 60 * scale, height: 60 * scale)
            let tilePath = Path(roundedRect: tileRect, cornerRadius: 14.5 * scale, style: .continuous)
            context.fill(
                tilePath,
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.086, green: 0.106, blue: 0.149),
                        Color(red: 0.051, green: 0.063, blue: 0.090),
                        Color(red: 0.031, green: 0.039, blue: 0.059),
                    ]),
                    center: pt(32, 29.5),
                    startRadius: 0,
                    endRadius: 38 * scale
                )
            )
            context.stroke(tilePath, with: .color(.white.opacity(0.14)), lineWidth: max(0.75, 1.0 * scale))

            // Faceted prism "M" polygons
            context.fill(
                polygon([(14, 15), (32, 26), (23.5, 30.5)]),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.969, green: 0.976, blue: 0.992),
                        Color(red: 0.784, green: 0.824, blue: 0.882),
                    ]),
                    startPoint: pt(14, 15),
                    endPoint: pt(32, 30)
                )
            )
            context.fill(
                polygon([(14, 15), (23.5, 30.5), (14, 49)]),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.863, green: 0.886, blue: 0.925),
                        Color(red: 0.588, green: 0.631, blue: 0.702),
                    ]),
                    startPoint: pt(14, 15),
                    endPoint: pt(22, 49)
                )
            )
            context.fill(
                polygon([(23.5, 30.5), (23.5, 43), (14, 49)]),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.757, green: 0.792, blue: 0.843),
                        Color(red: 0.498, green: 0.541, blue: 0.612),
                    ]),
                    startPoint: pt(23.5, 30.5),
                    endPoint: pt(14, 49)
                )
            )
            context.fill(
                polygon([(23.5, 30.5), (32, 26), (32, 36)]),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.898, green: 0.933, blue: 0.976),
                        Color(red: 0.690, green: 0.788, blue: 0.933),
                    ]),
                    startPoint: pt(23.5, 30.5),
                    endPoint: pt(32, 36)
                )
            )
            context.fill(
                polygon([(32, 26), (40.5, 30.5), (32, 36)]),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.722, green: 0.831, blue: 1.0),
                        Color(red: 0.486, green: 0.659, blue: 0.941),
                    ]),
                    startPoint: pt(32, 26),
                    endPoint: pt(40.5, 36)
                )
            )
            context.fill(
                polygon([(50, 15), (40.5, 30.5), (32, 26)]),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.808, green: 0.886, blue: 1.0),
                        Color(red: 0.529, green: 0.702, blue: 0.973),
                    ]),
                    startPoint: pt(50, 15),
                    endPoint: pt(32, 30)
                )
            )
            context.fill(
                polygon([(50, 15), (50, 49), (40.5, 30.5)]),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.596, green: 0.745, blue: 0.976),
                        Color(red: 0.369, green: 0.541, blue: 0.839),
                    ]),
                    startPoint: pt(50, 15),
                    endPoint: pt(42, 49)
                )
            )
            context.fill(
                polygon([(40.5, 30.5), (50, 49), (40.5, 43)]),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.510, green: 0.678, blue: 0.949),
                        Color(red: 0.302, green: 0.459, blue: 0.753),
                    ]),
                    startPoint: pt(40.5, 30.5),
                    endPoint: pt(50, 49)
                )
            )

            // Specular facet rim
            let outline = polygon([
                (14, 15), (32, 26), (50, 15), (50, 49),
                (40.5, 43), (40.5, 30.5), (32, 36),
                (23.5, 30.5), (23.5, 43), (14, 49),
            ])
            context.stroke(
                outline,
                with: .linearGradient(
                    Gradient(colors: [
                        Color.white.opacity(0.72),
                        Color(red: 0.843, green: 0.902, blue: 1.0).opacity(0.45),
                        Color(red: 0.608, green: 0.753, blue: 1.0).opacity(0.65),
                    ]),
                    startPoint: pt(14, 15),
                    endPoint: pt(50, 49)
                ),
                style: StrokeStyle(lineWidth: max(0.5, 0.75 * scale), lineJoin: .round)
            )

            // Stealth emerald indicator dot + glow
            let glowRect = CGRect(x: 26.5 * scale, y: 38 * scale, width: 11 * scale, height: 11 * scale)
            context.fill(
                Path(ellipseIn: glowRect),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.282, green: 0.925, blue: 0.608).opacity(0.55),
                        Color(red: 0.208, green: 0.831, blue: 0.522).opacity(0.16),
                        Color(red: 0.208, green: 0.831, blue: 0.522).opacity(0.0),
                    ]),
                    center: pt(32, 43.5),
                    startRadius: 0,
                    endRadius: 5.5 * scale
                )
            )
            let dotRect = CGRect(x: 30 * scale, y: 41.5 * scale, width: 4 * scale, height: 4 * scale)
            context.fill(
                Path(ellipseIn: dotRect),
                with: .color(Color(red: 0.275, green: 0.925, blue: 0.604))
            )
        }
        .frame(width: size, height: size)
    }
}
