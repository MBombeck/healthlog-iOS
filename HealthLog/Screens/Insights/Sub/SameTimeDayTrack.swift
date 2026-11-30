import SwiftUI

/// Where today's running total and the usual full day stand on one scale from
/// zero, as fractions of the track (#194, server 1.50.0).
///
/// Pure, so the placement is tested without a view. Every number is the
/// server's; this only places them. The scale leaves room past the usual
/// day's upper edge, and past today when today is further still, so neither
/// the band nor the fill ends flush with the track (the web's
/// `usual-day-track.tsx` uses the same rule).
enum SameTimeDayTrackScale {
    struct Placement: Equatable {
        /// The middle half of the usual full day (25th to 75th percentile).
        let bandStart: Double
        let bandEnd: Double
        /// The usual full day (median).
        let median: Double
        /// Today's running total.
        let today: Double
    }

    static func placement(today: Double, low: Double, median: Double, high: Double) -> Placement? {
        guard [today, low, median, high].allSatisfy(\.isFinite) else { return nil }
        let scale = max(high * 1.25, today * 1.05, median, 1)
        func fraction(_ value: Double) -> Double {
            min(1, max(0, max(0, value) / scale))
        }
        return Placement(
            bandStart: fraction(min(low, high)),
            bandEnd: fraction(max(low, high)),
            median: fraction(median),
            today: fraction(today)
        )
    }
}

/// **Today's total against the usual full day.** A quiet track, the usual
/// day's middle half as a band on it, a tick at its median and today's total
/// as the fill from zero. Monochrome like every chart of the app, in the same
/// measures and inks as ``LabRangeBar``: the band in the low series tint, the
/// fill in the series tint once today reached the usual range and in the mid
/// tint before (a morning below the range is the normal state, never a
/// warning). Decorative for VoiceOver: the figures and the framing line beside
/// it say the same in words.
struct SameTimeDayTrack: View {
    let placement: SameTimeDayTrackScale.Placement
    let reached: SameTimeDayRangeReached

    /// The measures of the track, shared with ``LabRangeBar``.
    enum Metrics {
        static let trackHeight: CGFloat = LabRangeBar.Metrics.trackHeight
        /// The band stands a little proud of the track, the tick prouder.
        static let bandHeight: CGFloat = 12
        static let tickHeight: CGFloat = 18
        static let tickWidth: CGFloat = 2
    }

    var body: some View {
        Canvas { context, size in
            draw(in: &context, size: size)
        }
        .frame(height: Metrics.tickHeight)
        .accessibilityHidden(true)
        .accessibilityIdentifier("insights.sameTimeBaseline.dayTrack")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let inset = Metrics.tickWidth / 2
        let width = max(0, size.width - 2 * inset)
        let midY = size.height / 2
        func x(_ fraction: Double) -> CGFloat {
            inset + width * fraction
        }

        let band = CGRect(
            x: x(placement.bandStart),
            y: midY - Metrics.bandHeight / 2,
            width: max(Metrics.trackHeight, x(placement.bandEnd) - x(placement.bandStart)),
            height: Metrics.bandHeight
        )
        context.fill(
            RoundedRectangle(cornerRadius: HLRadius.xs).path(in: band),
            with: .color(HLChartTints.seriesLow)
        )

        let track = CGRect(x: inset, y: midY - Metrics.trackHeight / 2, width: width, height: Metrics.trackHeight)
        context.fill(Capsule().path(in: track), with: .color(HLText.primary.opacity(HLChartGrid.lineOpacity)))

        let fillWidth = x(placement.today) - inset
        if fillWidth > 0 {
            let fill = CGRect(x: inset, y: track.minY, width: max(Metrics.trackHeight, fillWidth), height: Metrics.trackHeight)
            let ink = reached == .notYet ? HLChartTints.seriesMid : HLChartTints.series
            context.fill(Capsule().path(in: fill), with: .color(ink))
        }

        let tick = CGRect(
            x: x(placement.median) - Metrics.tickWidth / 2,
            y: midY - Metrics.tickHeight / 2,
            width: Metrics.tickWidth,
            height: Metrics.tickHeight
        )
        context.fill(Capsule().path(in: tick), with: .color(HLText.primary))
    }
}
