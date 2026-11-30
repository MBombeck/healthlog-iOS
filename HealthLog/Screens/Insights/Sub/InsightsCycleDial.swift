import SwiftUI

/// **The cycle's dial in the score row** of the Insights overview.
///
/// Decided 27 Nov with the compact score row (web PR #1634): the cycle joins
/// the row as one more tile for an account that tracks it, and the cycle
/// card further down drops its dial. The tile draws the ring the cycle page
/// does (`CycleScreenModel.ringModel`), static, in the cycle's own phase
/// palette, at the size of the score rings beside it, with the cycle day in
/// its centre the way a score ring carries its number.
///
/// **Privacy:** logs nothing.
struct InsightsCycleDial: View {
    let model: HLCycleRing.Model
    /// The cycle day in the centre ("14").
    let day: String
    var diameter: CGFloat = InsightsScoreTile.ringDiameter

    var body: some View {
        ZStack {
            HLCycleRing(
                model: model,
                motion: .none,
                glow: .off,
                accessibilityLabel: String(localized: "cycle.home.title"),
                accessibilityValue: day
            )
            // The ring keeps a margin for its glow inside its frame; the frame is
            // widened by that margin so the drawn ring has the score rings' side.
            .frame(width: Self.frameSide(forRing: diameter), height: Self.frameSide(forRing: diameter))
            .frame(width: diameter, height: diameter)
            Text(verbatim: day)
                .hlText(.compactValue)
                .lineLimit(1)
                .minimumScaleFactor(HLScoreRing.centreValueScaleFloor)
        }
        // The tile reads name, day and phase aloud.
        .accessibilityHidden(true)
    }

    /// The side ``HLCycleRing`` needs to draw a ring of `diameter`.
    nonisolated static func frameSide(forRing diameter: CGFloat) -> CGFloat {
        diameter / HLCycleRing.drawnFraction
    }
}
