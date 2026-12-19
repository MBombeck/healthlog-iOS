import Foundation

/// Which HRV measure the Today HRV slot and the vitals row show (#2013).
///
/// The one HRV rule (``HRVMeasureRule``): RMSSD whenever the account has any,
/// SDNN only without. The slot keeps its layout row (`hrv`: order,
/// visibility, pin) and shows the RMSSD tile in it, the way the pulse slot
/// shows the resting series (``DashboardPulseTileSource/slots(for:digest:restingState:pulseTileVisible:hrvMeasure:)``).
/// RMSSD has no layout row of its own, so its tile never stands beside the slot.
///
/// Pure, so the slot contract is unit-testable without a SwiftUI host.
enum DashboardHRVTileSource {
    /// The account's HRV measure as Today knows it.
    ///
    /// The recovery family, once loaded, counts every reading of both
    /// measures (the summaries slice, all time). Before it has loaded, the
    /// RMSSD tile's own read stands in: a ready read, or readings older than
    /// the window, mean the account has RMSSD. A read still running keeps
    /// SDNN, as the slot always showed.
    static func measure(
        family: RecoveryInsightsDTO?,
        rmssdState: MetricDataState?,
        blocked: Set<MetricKind> = []
    ) -> MetricKind {
        if let family {
            return family.hrvMeasure(blocked: blocked) ?? .hrv
        }
        let rmssdHasReadings = switch rmssdState {
        case .ready, .empty(.outsideRange): true
        default: false
        }
        // SDNN's presence is not known here; counting it as present lets a
        // switched-off RMSSD give way to it, as the server does.
        return HRVMeasureRule.primary(
            hasReadings: { $0 == .hrvRMSSD ? rmssdHasReadings : true },
            blocked: blocked
        ) ?? .hrv
    }
}
