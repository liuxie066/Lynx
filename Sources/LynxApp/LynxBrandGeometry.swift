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
