import SwiftUI

/// Five-tier architectural elevation scale for Lynx's macOS interface.
///
/// Ordered strictly from recessed/canvas plane (`.flat`) up to independent overlays (`.floating`).
/// Every interactive or structural surface maps to a single semantic tier so depth cues stay crisp,
/// restrained, and consistent across all pages in both light and dark appearances.
enum ElevationLevel: Int, CaseIterable, Sendable, Comparable {
    /// Level 0 — Canvas, sidebar, recessed input wells (`TahoeInputContainer`),
    /// segmented tracks, and nested `Theme.subtle` rows. No drop shadow.
    case flat = 0

    /// Level 1 — Slightly raised tactile controls inside recessed tracks or grids
    /// (active `MarketPicker` / `MenuBarMarketPicker` thumb, `AppearanceOptionTile` preview).
    case control = 1

    /// Level 2 — Primary content containers (`Card`) resting on `Theme.canvas`.
    case card = 2

    /// Level 3 — Unified 52pt sticky toolbar when content scrolls beneath it
    /// (continuously modulated by `scrollEdgeProgress` in `0...1`).
    case stickyChrome = 3

    /// Level 4 — Independent floating overlays above chrome (capsule Toast, floating callouts).
    case floating = 4

    static func < (lhs: ElevationLevel, rhs: ElevationLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A single optical shadow pass emitted by the multi-layer synthesis algorithm.
struct ShadowLayer: Equatable, Sendable {
    let x: CGFloat
    let y: CGFloat
    let radius: CGFloat
    let opacity: Double
}

/// sRGB shadow tint color (stored as raw channels so synthesis stays pure and deterministic).
struct ShadowTint: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    static func hex(_ value: UInt32) -> ShadowTint {
        ShadowTint(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }

    func color(opacity: Double) -> Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }
}

/// Parametric physical description of one elevation tier.
///
/// Models light occlusion as a contact anchor (`yContact`, `radiusContact`, `contactShare`)
/// combined with exponentially expanding penumbra/ambient passes up to (`yMax`, `radiusMax`).
struct ElevationSpec: Equatable, Sendable {
    let layerCount: Int
    let yContact: CGFloat
    let yMax: CGFloat
    let radiusContact: CGFloat
    let radiusMax: CGFloat
    let offsetExponent: Double
    let radiusExponent: Double
    let contactShare: Double
    let decayPower: Double
    let lightTotalAlpha: Double
    let darkTotalAlpha: Double
    let darkTopRimOpacity: Double

    static let flat = ElevationSpec(
        layerCount: 0,
        yContact: 0,
        yMax: 0,
        radiusContact: 0,
        radiusMax: 0,
        offsetExponent: 1,
        radiusExponent: 1,
        contactShare: 0,
        decayPower: 1,
        lightTotalAlpha: 0,
        darkTotalAlpha: 0,
        darkTopRimOpacity: 0
    )
}

/// Complete multi-layer shadow configuration for the application.
///
/// Synthesis combines three established UI lighting principles:
/// 1. **Global overhead light rig**: consistent `(lightX, lightY)` direction across all tiers.
/// 2. **Exponential contact + penumbra layering**: power-law easing for `y` and `blurRadius`
///    avoids the muddy grey halo of single-pass Gaussian blurs.
/// 3. **Exact Porter-Duff energy conservation**: given normalized per-layer weights `u_i`
///    (`sum(u_i) == 1`) and a tier opacity budget `A`, setting `alpha_i = 1 - (1 - A)^u_i`
///    guarantees `1 - prod(1 - alpha_i) == A` regardless of layer count.
/// 4. **Cool-graphite tinting + dark-mode rim light**: light mode inherits a subtle cool slate
///    hue (`#141923`) from `#F5F5F7` / `#0067D9`; dark mode pairs deeper obsidian grounding
///    (`#000000`) with a subtle 1pt top specular edge highlight.
struct ElevationProfile: Equatable, Sendable {
    let lightX: CGFloat
    let lightY: CGFloat
    let lightTint: ShadowTint
    let darkTint: ShadowTint
    let increasedContrastScale: Double

    let control: ElevationSpec
    let card: ElevationSpec
    let stickyChrome: ElevationSpec
    let floating: ElevationSpec

    /// Default Lynx shadow profile: restrained, architectural macOS depth hierarchy.
    static let lynxDefault = ElevationProfile(
        lightX: 0,
        lightY: 1.0,
        // Cool graphite ink matching #F5F5F7 canvas & glacier-blue accent (never muddy warm grey).
        lightTint: .hex(0x141923),
        darkTint: .hex(0x000000),
        // In High Contrast mode, borders lead and diffuse shadows pull back cleanly.
        increasedContrastScale: 0.35,
        control: ElevationSpec(
            layerCount: 2,
            yContact: 0.5,
            yMax: 1.5,
            radiusContact: 0.75,
            radiusMax: 3.0,
            offsetExponent: 1.8,
            radiusExponent: 2.0,
            contactShare: 0.52,
            decayPower: 1.0,
            lightTotalAlpha: 0.085,
            darkTotalAlpha: 0.30,
            darkTopRimOpacity: 0.09
        ),
        card: ElevationSpec(
            layerCount: 3,
            yContact: 0.5,
            yMax: 4.5,
            radiusContact: 1.0,
            radiusMax: 12.0,
            offsetExponent: 2.0,
            radiusExponent: 2.15,
            contactShare: 0.44,
            decayPower: 1.15,
            lightTotalAlpha: 0.068,
            darkTotalAlpha: 0.28,
            darkTopRimOpacity: 0.07
        ),
        stickyChrome: ElevationSpec(
            layerCount: 3,
            yContact: 1.0,
            yMax: 8.0,
            radiusContact: 1.5,
            radiusMax: 18.0,
            offsetExponent: 2.0,
            radiusExponent: 2.1,
            contactShare: 0.44,
            decayPower: 1.1,
            lightTotalAlpha: 0.095,
            darkTotalAlpha: 0.36,
            darkTopRimOpacity: 0.0
        ),
        floating: ElevationSpec(
            layerCount: 4,
            yContact: 1.0,
            yMax: 14.0,
            radiusContact: 1.5,
            radiusMax: 28.0,
            offsetExponent: 2.1,
            radiusExponent: 2.2,
            contactShare: 0.38,
            decayPower: 1.15,
            lightTotalAlpha: 0.15,
            darkTotalAlpha: 0.48,
            darkTopRimOpacity: 0.10
        )
    )

    func spec(for level: ElevationLevel) -> ElevationSpec {
        switch level {
        case .flat: return .flat
        case .control: return control
        case .card: return card
        case .stickyChrome: return stickyChrome
        case .floating: return floating
        }
    }

    func tint(isDark: Bool) -> ShadowTint {
        isDark ? darkTint : lightTint
    }

    func topRimOpacity(
        for level: ElevationLevel,
        isDark: Bool,
        increasedContrast: Bool = false,
        intensity: Double = 1.0
    ) -> Double {
        guard isDark, !increasedContrast else { return 0 }
        let clamped = min(1.0, max(0.0, intensity))
        guard clamped > 0.001 else { return 0 }
        return spec(for: level).darkTopRimOpacity * clamped
    }

    /// Synthesizes ordered shadow layers (tight contact -> mid penumbra -> ambient diffusion).
    func synthesizeLayers(
        for level: ElevationLevel,
        isDark: Bool,
        increasedContrast: Bool = false,
        intensity: Double = 1.0
    ) -> [ShadowLayer] {
        let spec = spec(for: level)
        let clampedIntensity = min(1.0, max(0.0, intensity))
        guard spec.layerCount > 0, clampedIntensity > 0.001 else { return [] }

        let baseAlpha = isDark ? spec.darkTotalAlpha : spec.lightTotalAlpha
        let contrastScale = increasedContrast ? increasedContrastScale : 1.0
        let targetAlpha = min(0.95, max(0.0, baseAlpha * contrastScale * clampedIntensity))
        guard targetAlpha > 0.0005 else { return [] }

        if spec.layerCount == 1 {
            return [
                ShadowLayer(
                    x: lightX * spec.yMax,
                    y: lightY * spec.yMax,
                    radius: spec.radiusMax,
                    opacity: targetAlpha
                )
            ]
        }

        let weights = normalizedWeights(
            count: spec.layerCount,
            contactShare: spec.contactShare,
            decayPower: spec.decayPower
        )

        let denom = Double(spec.layerCount - 1)
        return (0..<spec.layerCount).map { index in
            let t = Double(index) / denom
            let yDistance = spec.yContact + (spec.yMax - spec.yContact) * CGFloat(pow(t, spec.offsetExponent))
            let radius = spec.radiusContact + (spec.radiusMax - spec.radiusContact) * CGFloat(pow(t, spec.radiusExponent))
            // Exact Porter-Duff source-over budget conservation:
            // 1 - prod(1 - alpha_i) == targetAlpha.
            let alpha = 1.0 - pow(1.0 - targetAlpha, weights[index])
            return ShadowLayer(
                x: lightX * yDistance,
                y: lightY * yDistance,
                radius: radius,
                opacity: alpha
            )
        }
    }

    /// Computes exact composite peak opacity of a synthesized layer stack under source-over blending.
    static func compositeOpacity(of layers: [ShadowLayer]) -> Double {
        let transmittance = layers.reduce(1.0) { partial, layer in
            partial * (1.0 - layer.opacity)
        }
        return 1.0 - transmittance
    }

    private func normalizedWeights(count: Int, contactShare: Double, decayPower: Double) -> [Double] {
        guard count > 1 else { return [1.0] }
        let clampedContact = min(0.9, max(0.1, contactShare))
        let spreadCount = count - 1
        let rawSpread: [Double] = (0..<spreadCount).map { offset in
            let remaining = Double(spreadCount - offset) / Double(spreadCount)
            return pow(remaining, decayPower)
        }
        let spreadSum = rawSpread.reduce(0, +)
        let spreadBudget = 1.0 - clampedContact
        var weights = [clampedContact]
        weights.append(contentsOf: rawSpread.map { spreadBudget * ($0 / spreadSum) })
        return weights
    }
}

private struct LynxElevationProfileKey: EnvironmentKey {
    static let defaultValue: ElevationProfile = .lynxDefault
}

extension EnvironmentValues {
    var lynxElevationProfile: ElevationProfile {
        get { self[LynxElevationProfileKey.self] }
        set { self[LynxElevationProfileKey.self] = newValue }
    }
}

private struct LynxElevationModifier: ViewModifier {
    let level: ElevationLevel
    let intensity: Double

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.lynxElevationProfile) private var profile

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let tint = profile.tint(isDark: isDark)
        let layers = profile.synthesizeLayers(
            for: level,
            isDark: isDark,
            increasedContrast: contrast == .increased,
            intensity: intensity
        )
        applyLayers(layers, tint: tint, to: content)
    }

    // Unrolled static branches keep SwiftUI's view identity tree stable without AnyView erasure.
    @ViewBuilder
    private func applyLayers(_ layers: [ShadowLayer], tint: ShadowTint, to content: Content) -> some View {
        switch layers.count {
        case 0:
            content
        case 1:
            content
                .shadow(color: tint.color(opacity: layers[0].opacity), radius: layers[0].radius, x: layers[0].x, y: layers[0].y)
        case 2:
            content
                .shadow(color: tint.color(opacity: layers[0].opacity), radius: layers[0].radius, x: layers[0].x, y: layers[0].y)
                .shadow(color: tint.color(opacity: layers[1].opacity), radius: layers[1].radius, x: layers[1].x, y: layers[1].y)
        case 3:
            content
                .shadow(color: tint.color(opacity: layers[0].opacity), radius: layers[0].radius, x: layers[0].x, y: layers[0].y)
                .shadow(color: tint.color(opacity: layers[1].opacity), radius: layers[1].radius, x: layers[1].x, y: layers[1].y)
                .shadow(color: tint.color(opacity: layers[2].opacity), radius: layers[2].radius, x: layers[2].x, y: layers[2].y)
        default:
            content
                .shadow(color: tint.color(opacity: layers[0].opacity), radius: layers[0].radius, x: layers[0].x, y: layers[0].y)
                .shadow(color: tint.color(opacity: layers[1].opacity), radius: layers[1].radius, x: layers[1].x, y: layers[1].y)
                .shadow(color: tint.color(opacity: layers[2].opacity), radius: layers[2].radius, x: layers[2].x, y: layers[2].y)
                .shadow(color: tint.color(opacity: layers[3].opacity), radius: layers[3].radius, x: layers[3].x, y: layers[3].y)
        }
    }
}

private struct LynxTopRimModifier<RimShape: InsettableShape>: ViewModifier {
    let level: ElevationLevel
    let shape: RimShape
    let intensity: Double

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.lynxElevationProfile) private var profile

    func body(content: Content) -> some View {
        let rimOpacity = profile.topRimOpacity(
            for: level,
            isDark: colorScheme == .dark,
            increasedContrast: contrast == .increased,
            intensity: intensity
        )
        content.overlay {
            if rimOpacity > 0.001 {
                shape
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(rimOpacity), location: 0.0),
                                .init(color: Color.white.opacity(rimOpacity * 0.25), location: 0.18),
                                .init(color: .clear, location: 0.45)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// Applies Lynx's default multi-layer physical shadow for the given semantic elevation tier.
    ///
    /// **Performance note**: Always apply this to a lightweight background `Shape` (e.g.
    /// `RoundedRectangle` or `Capsule`) rather than a complex content subtree containing tables
    /// or lists, so Core Animation avoids multi-pass offscreen rasterization of child content.
    func lynxElevation(_ level: ElevationLevel, intensity: Double = 1.0) -> some View {
        modifier(LynxElevationModifier(level: level, intensity: intensity))
    }

    /// Adds a subtle overhead specular rim highlight on raised dark-mode surfaces.
    func lynxTopRimHighlight<S: InsettableShape>(
        _ level: ElevationLevel,
        in shape: S,
        intensity: Double = 1.0
    ) -> some View {
        modifier(LynxTopRimModifier(level: level, shape: shape, intensity: intensity))
    }
}
