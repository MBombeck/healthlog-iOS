import SwiftUI

/// **S4b (marathon b182) — the shared leaf-tile SURFACE for the switchable
/// Insights score tiles.**
///
/// One helper all five ring cards wrap their lockup in, so the per-style surface
/// branch (mono `HLCard` / one shared neutral gradient) lives in
/// exactly ONE place. The content lockup (ring / number / label) is supplied by
/// the card; this view only decides the chrome. Removability post-selection is
/// mechanical: inline the winning branch and delete the rest.
///
/// - **mono** (A / B / D / E): the plain `HLCard` surface — identical chrome to
///   every other card in the app (kills the R5 cross-screen inconsistency).
/// - The glass surfaces (C, P4) are gone: a tile is content, and glass only
///   floats above content.
/// - **restrainedGradient** (F): ONE shared very-subtle warm-neutral gradient on
///   every tile (drops the eight per-metric hues), reusing the existing glow +
///   border + shadow chrome from `WellnessGradientCard` so the grid reads as one
///   calm field with gentle depth instead of a rainbow.
struct InsightsTileSurface<Content: View>: View {
    let appearance: InsightsTileAppearance
    /// Grid index — phase-offsets the restrained-gradient "living light" breath so
    /// neighbouring tiles never pulse in unison (reused from `WellnessTileMotion`).
    var glowPhaseIndex: Int = 0
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// `false` once the overview's motion window has closed.
    @Environment(\.insightsRingMotionActive) private var motionActive

    /// Live Low-Power read — the breath drops to its static mid value when on,
    /// mirroring the canonical gate on the cycle-glow drivers.
    private var lowPower: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: HLRadius.card, style: .continuous)
    }

    var body: some View {
        switch appearance.surface {
        case .mono:
            // Fills the height its grid row offers, so the tiles of a row
            // stand equally tall. Outside a row nothing offers more height.
            HLCard { content.frame(maxHeight: .infinity) }
        case .restrainedGradient:
            gradientSurface
        }
    }

    /// Concept F — one shared neutral warm gradient on every tile, with the same
    /// breathing white radial lift + border + shadow as `WellnessGradientCard` so
    /// the depth reads as quiet life, not decoration.
    private var gradientSurface: some View {
        content
            .padding(HLSpace.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background {
                ZStack {
                    Self.sharedNeutralGradient
                    glow
                }
            }
            .clipShape(cardShape)
            .overlay(
                cardShape.strokeBorder(HLColor.wellnessTileBorder, lineWidth: 1)
            )
            .hlShadow(HLShadow.cardLight)
    }

    /// The SINGLE shared neutral gradient for Concept F — a hair-lighter top
    /// corner blending to the shared near-black `wellnessGradientDark` base. One
    /// tone on every tile, so the grid reads as one calm field, not a rainbow.
    static var sharedNeutralGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(
                    color: HLColor.wellnessGradientDark.blended(with: .white, fraction: 0.06),
                    location: 0
                ),
                .init(color: HLColor.wellnessGradientDark, location: 1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// The breathing white radial lift (reused from `WellnessGradientCard`).
    /// Static at the mid (`breath == 0`) value under Reduce Motion OR Low-Power;
    /// otherwise a slow sine breath phase-offset per tile. The `TimelineView` is
    /// capped to the canonical 20 fps driver interval (matching the prism /
    /// cycle-glow drivers) instead of running at full display refresh, and
    /// `paused:` collapses it to its still frame when gated.
    @ViewBuilder
    private var glow: some View {
        let paused = WellnessTileMotion.isPaused(reduceMotion: reduceMotion, lowPower: lowPower, atRest: !motionActive)
        TimelineView(.animation(minimumInterval: WellnessTileMotion.frameInterval, paused: paused)) { context in
            let b = paused
                ? 0
                : WellnessTileMotion.breath(
                    seconds: context.date.timeIntervalSinceReferenceDate,
                    index: glowPhaseIndex
                )
            radialGlow(
                opacityScale: WellnessTileMotion.opacityScale(breath: b),
                endRadius: WellnessTileMotion.endRadius(breath: b)
            )
        }
    }

    private func radialGlow(opacityScale: Double, endRadius: CGFloat) -> some View {
        RadialGradient(
            colors: [HLColor.wellnessTileGlow.opacity(opacityScale), Color.clear],
            center: .center,
            startRadius: 0,
            endRadius: endRadius
        )
    }
}

#Preview("Insights tile") {
    ScrollView {
        HLAdaptiveGrid(minimumTileWidth: HLAdaptiveGrid.ringTileMinimumWidth, maximumColumns: 4, evenColumns: true) {
            previewTile(score: 84, tone: .band(.good), label: "Readiness", index: 0)
            previewTile(score: 32, tone: .band(.low), label: "Sleep score", index: 1)
        }
        .padding(HLSpace.lg)
    }
    .background(HLSurface.primary)
}

@MainActor
private func previewTile(score: Double, tone: HLScoreRingTone, label: String, index: Int) -> some View {
    let appearance = InsightsTileStyle.shippingDefault.appearance
    return InsightsTileSurface(appearance: appearance, glowPhaseIndex: index) {
        VStack(spacing: HLSpace.sm) {
            HLScoreRingLockup(
                fraction: score / 100,
                value: "\(Int(score))",
                tone: tone,
                accessibilityLabel: "\(label) \(Int(score))"
            )
            Text(label)
                .font(.hlSubhead.weight(.medium))
                .foregroundStyle(appearance.labelColor)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, HLSpace.xs)
    }
}
