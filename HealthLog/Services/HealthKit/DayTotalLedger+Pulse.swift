import Foundation

/// The ten-minute pulse windows this device sent, by UTC day
/// (``HRBucketSyncLedger/day(of:)``).
///
/// A window is taken back only when it stands here. Up to 1.8 the list lay in
/// the settings and travelled in a backup, and a day without one counted as
/// "all windows": a new phone whose Apple Health was still filling up could
/// delete the pulse of a month over one reported deletion. Nothing is taken
/// over from there. A window sent before the update is therefore not taken back
/// when its pulse is deleted.
extension DayTotalLedger {
    private static let pulsePrefix = "pulse"

    private static func pulseKey(_ day: Int) -> String {
        key(series: pulsePrefix, day: CalendarDate.key(forPicked: HRBucketSyncLedger.start(ofDay: day), calendar: utc))
    }

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    /// The windows sent, for those of `days` that have any.
    func pulseWindows(of days: some Sequence<Int>, ownerID: String?) -> [Int: HRBucketWindowSet] {
        let stored = windows(ownerID: ownerID)
        guard !stored.isEmpty else { return [:] }
        return days.reduce(into: [:]) { result, day in
            result[day] = stored[Self.pulseKey(day)].map(HRBucketWindowSet.init(bits:))
        }
    }

    /// Before the request: the server may have these windows from here on.
    func notePulse(_ starts: [Date], day: Int, ownerID: String?, now: Date) {
        change(day, ownerID: ownerID, now: now) { set in
            starts.forEach { set.insert($0) }
        }
    }

    /// The server removed them.
    func removePulse(_ starts: [Date], day: Int, ownerID: String?, now: Date) {
        change(day, ownerID: ownerID, now: now) { set in
            starts.forEach { set.remove($0) }
        }
    }

    private func change(_ day: Int, ownerID: String?, now: Date, _ mutate: (inout HRBucketWindowSet) -> Void) {
        updateWindows(ownerID: ownerID, now: now) { windows in
            let key = Self.pulseKey(day)
            var set = windows[key].map(HRBucketWindowSet.init(bits:)) ?? HRBucketWindowSet()
            mutate(&set)
            windows[key] = set.bits
        }
    }
}
