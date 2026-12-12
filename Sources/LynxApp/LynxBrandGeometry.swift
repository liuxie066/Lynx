import SwiftUI
#if canImport(LynxCore)
import LynxCore
#endif

/// Exact V3 silhouette in its original 1024-unit coordinate space.
enum LynxBrandGeometry {
    enum Facet: Int, CaseIterable { case upperLeft, upperRight, lowerLeft, lowerRight }
    static func path(for facet: Facet, in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 586
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + (x - 512) * scale, y: rect.midY + (y - 511) * scale)
        }
        let path = CGMutablePath()
        switch facet {
        case .upperLeft:
            path.move(to: p(244.00, 234.00))
            path.addQuadCurve(to: p(257.15, 227.12), control: p(244.00, 218.00))
            path.addLine(to: p(481.85, 382.88))
            path.addQuadCurve(to: p(495.00, 408.00), control: p(495.00, 392.00))
            path.addLine(to: p(495.00, 524.00))
            path.addQuadCurve(to: p(479.33, 536.75), control: p(495.00, 540.00))
            path.addLine(to: p(259.67, 491.25))
            path.addQuadCurve(to: p(244.00, 472.00), control: p(244.00, 488.00))
            path.closeSubpath()

        case .upperRight:
            path.move(to: p(766.85, 227.12))
            path.addQuadCurve(to: p(780.00, 234.00), control: p(780.00, 218.00))
            path.addLine(to: p(780.00, 472.00))
            path.addQuadCurve(to: p(764.33, 491.25), control: p(780.00, 488.00))
            path.addLine(to: p(544.67, 536.75))
            path.addQuadCurve(to: p(529.00, 524.00), control: p(529.00, 540.00))
            path.addLine(to: p(529.00, 408.00))
            path.addQuadCurve(to: p(542.15, 382.88), control: p(529.00, 392.00))
            path.closeSubpath()

        case .lowerLeft:
            path.move(to: p(270.33, 538.22))
            path.addQuadCurve(to: p(275.68, 529.20), control: p(260.00, 526.00))
            path.addLine(to: p(479.32, 570.80))
            path.addQuadCurve(to: p(495.00, 590.00), control: p(495.00, 574.00))
            path.addLine(to: p(495.00, 788.00))
            path.addQuadCurve(to: p(484.67, 791.78), control: p(495.00, 804.00))
            path.closeSubpath()

        case .lowerRight:
            path.move(to: p(748.32, 529.20))
            path.addQuadCurve(to: p(753.67, 538.22), control: p(764.00, 526.00))
            path.addLine(to: p(539.33, 791.78))
            path.addQuadCurve(to: p(529.00, 788.00), control: p(529.00, 804.00))
            path.addLine(to: p(529.00, 590.00))
            path.addQuadCurve(to: p(544.68, 570.80), control: p(529.00, 574.00))
            path.closeSubpath()

        }
        return Path(path)
    }
}

struct LynxMark: View {
    var elapsed: Double = 1.5

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            var combined = Path()
            for facet in LynxBrandGeometry.Facet.allCases {
                let path = LynxBrandGeometry.path(for: facet, in: bounds)
                combined.addPath(path)
                var layer = context
                let t = min(1, max(0, (elapsed - Double(facet.rawValue) * 0.045) / 0.445))
                let progress = 1 - pow(1 - t, 4)
                let left = facet == .upperLeft || facet == .lowerLeft
                let upper = facet == .upperLeft || facet == .upperRight
                layer.opacity = progress
                layer.translateBy(x: size.width / 2, y: size.height / 2)
                layer.translateBy(x: (left ? -1 : 1) * 16 * (1 - progress), y: (upper ? -1 : 1) * 16 * (1 - progress))
                layer.rotate(by: .degrees((left ? -3.5 : 3.5) * (1 - progress)))
                layer.scaleBy(x: 0.94 + 0.06 * progress, y: 0.94 + 0.06 * progress)
                layer.translateBy(x: -size.width / 2, y: -size.height / 2)
                layer.fill(path, with: .color(Theme.ink.opacity(upper ? 1 : 0.86)))
            }
            if elapsed > 0.5, elapsed < 1.05 {
                var highlight = context
                highlight.clip(to: combined)
                let x = -size.width + size.width * 3 * (elapsed - 0.5) / 0.55
                let width = size.width * 0.28
                highlight.fill(Path(bounds), with: .linearGradient(
                    Gradient(colors: [.clear, .white.opacity(0.3), .clear]),
                    startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: x + width, y: width * 0.53)
                ))
            }
        }.accessibilityHidden(true)
    }
}

/// Build the five ridges once in the design's 1440 × 480 coordinate space.
struct GlacierBackdrop: View {
    let welcome: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState<Bool> private var appeared = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private struct Ridge {
        let outline: Path
        let contours: [Path]
        let opacity: Double
    }

    private static let ridges: [Ridge] = {
        let heights: [[CGFloat]] = [
            [96,122,100,114,164,152,183,169,213,228,235,218,194,159,178,106,129,74,100],
            [163,144,172,201,200,238,229,257,245,271,246,249,214,207,156,183,140,160,117],
            [182,212,200,230,269,267,285,287,303,290,311,266,247,254,226,196,213,155,191],
            [226,247,261,288,284,318,329,339,346,347,319,328,293,284,276,236,221,247,209],
            [292,319,309,335,349,344,380,374,393,381,397,361,346,356,306,317,284,301,269]
        ]
        var seed = 13
        return heights.enumerated().map { index, samples in
            var points = samples
            var roughness: CGFloat = index < 3 ? 31 : 16
            for _ in 0..<6 {
                var refined = [points[0]]
                for (left, right) in zip(points, points.dropFirst()) {
                    seed = seed * 16807 % 2147483647
                    let noise = CGFloat(seed) / 2147483647 - 0.5
                    refined.append((left + right) / 2 + noise * roughness)
                    refined.append(right)
                }
                points = refined
                roughness *= 0.57
            }
            let dx = 1440 / CGFloat(points.count - 1)
            let edge = points.enumerated().map { CGPoint(x: CGFloat($0.offset) * dx, y: $0.element) }
            var outline = Path()
            outline.addLines(edge)
            let contours = (1...10).map { level in
                var path = Path()
                let n = CGFloat(level), phase = CGFloat(index)
                for i in stride(from: 0, to: edge.count, by: 4) {
                    let p = edge[i]
                    let offset = pow(n, 1.12) * (4.6 + 1.65 * sin(p.x / 113 + phase))
                    let y = p.y + offset + 12 * sin(n / 7) * cos(p.x / 47 + phase)
                    if i == 0 { path.move(to: CGPoint(x: p.x, y: y)) }
                    else { path.addLine(to: CGPoint(x: p.x, y: y)) }
                }
                return path
            }
            return Ridge(outline: outline, contours: contours, opacity: [0.17, 0.23, 0.28, 0.35, 0.4][index])
        }
    }()

    var body: some View {
        let dark = scheme == .dark
        let ice = Theme.glacierIce
        GeometryReader { proxy in
            if welcome {
                LinearGradient(colors: [Theme.glacierSky, Theme.glacierFog], startPoint: UnitPoint(x: 0.5, y: 0.39), endPoint: .bottom)
            } else {
                Theme.canvas
            }
            Canvas { context, size in
                context.scaleBy(x: size.width / 1440, y: size.height / 480)
                for ridge in Self.ridges {
                    var fill = ridge.outline
                    fill.addLine(to: CGPoint(x: 1440, y: 480))
                    fill.addLine(to: CGPoint(x: 0, y: 480))
                    context.fill(fill, with: .linearGradient(
                        Gradient(colors: [ice.opacity(ridge.opacity), Theme.glacierSky.opacity(ridge.opacity)]),
                        startPoint: CGPoint(x: 0, y: fill.boundingRect.minY), endPoint: CGPoint(x: 0, y: 480)
                    ))
                    context.stroke(ridge.outline, with: .color(ice.opacity(ridge.opacity + 0.12)), lineWidth: 0.75)
                    for (i, path) in ridge.contours.enumerated() {
                        context.stroke(path, with: .color(ice.opacity(0.171 - 0.014 * Double(i))), lineWidth: 0.65)
                    }
                }
            }
            .mask(LinearGradient(colors: welcome
                ? [.white, .white.opacity(0.85), .clear, .clear, .white.opacity(0.85), .white]
                : [.white, .clear, .clear, .white], startPoint: .leading, endPoint: .trailing))
            .opacity(contrast == .increased ? 0.12 : (welcome ? (dark ? 0.84 : 1) : 0.3))
            .opacity(appeared || !welcome ? 1 : 0)
            .animation(.easeOut(duration: reduceMotion ? 0.2 : 1.32), value: appeared)
            .onAppear { appeared = true }
            .frame(height: proxy.size.height * (welcome ? 0.62 : 0.38))
            .offset(y: proxy.size.height * (welcome ? 0.38 : 0.69))
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}
