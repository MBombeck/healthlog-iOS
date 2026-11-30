import SwiftUI

/// Where a tile's means stand against the person's target range (server
/// 1.50, key `dashboard.tile-comparison-bands`). The server judges and words
/// it (`tiles.comparison`); this type only carries that to the tile: the
/// band as the shared band token, the line as it comes. Nothing here
/// compares a value with a limit or picks a wording.
///
/// Without the key, or without an entry for the tile, nothing resolves and
/// the tile stays as it was.
public struct DashboardTileDeviation: Equatable, Sendable {
    typealias Verdict = DashboardTileComparison.Verdict

    /// The means of the comparison line.
    var avg7: Verdict?
    var avg30: Verdict?
    /// The server's line under the value; `nil` or empty, no line.
    var line: String?

    public static let none = Self()

    /// The band the line is drawn in: that of the mean whose side it names,
    /// which by the server's rule is the week's where it has a side, else
    /// the month's. Unclear, the week's, else the month's; none, text colour.
    var lineBand: DashboardTileComparison.Band? {
        if let sided = [avg7, avg30].compactMap(\.self).first(where: { $0.side != nil }) {
            // The line names this mean: its band, or text colour without one.
            return sided.band
        }
        return avg7?.band ?? avg30?.band
    }

    /// The widget id the server files a tile under. The resting heart rate
    /// stands in the pulse tile's slot, so it reads the pulse's entry.
    static func widgetId(for kind: MetricKind) -> String? {
        kind == .restingHeartRate ? DashboardWidgetId.pulse : DashboardWidgetId.id(forMetricKind: kind)
    }

    static func resolve(
        kind: MetricKind,
        snapshot: DashboardSnapshotBriefing?,
        isOpen: Bool = ServerFeatureKeys.isOpen(.dashboardTileComparisonBands)
    ) -> Self {
        guard isOpen, let id = widgetId(for: kind),
              let comparison = snapshot?.tileComparison[id] else { return .none }
        let line = comparison.line.flatMap { $0.isEmpty ? nil : $0 }
        return Self(avg7: comparison.avg7, avg30: comparison.avg30, line: line)
    }
}

extension DashboardTileComparison.Band {
    /// The shared band token of the score rings.
    var token: HLScoreBandPalette.Token {
        switch self {
        case .good: HLScoreBandPalette.good
        case .fair: HLScoreBandPalette.fair
        case .low: HLScoreBandPalette.low
        }
    }

    var color: Color {
        token.color
    }
}
