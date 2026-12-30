import Foundation

/// What a configurable Watch widget reads (#370): the phone's snapshot
/// and what was tapped on the wrist since. In the gallery, before the phone
/// has sent anything, the example stands in its place.
struct WatchWidgetSource {
    let snapshot: WatchSnapshot
    var tracker = WatchDoseTracker()
    var isSample = false

    static func sample(now: Date) -> WatchWidgetSource {
        WatchWidgetSource(snapshot: WatchWidgetSample.snapshot(now: now), isSample: true)
    }

    static func current(isPreview: Bool, now: Date) -> WatchWidgetSource {
        let snapshot = WatchSnapshotStore().read() ?? .placeholder
        if isPreview, snapshot.isCleared { return .sample(now: now) }
        return WatchWidgetSource(snapshot: snapshot, tracker: WatchLocalStore.doses.read() ?? WatchDoseTracker())
    }

    func frame(at date: Date, calendar: Calendar = .current) -> WatchDoseFrame {
        isSample ? WatchWidgetSample.doseFrame(now: date) : snapshot.doseFrame(at: date, calendar: calendar, tracker: tracker)
    }

    /// Every moment ahead at which a dose, or the day of a value, changes.
    func doseMoments(after now: Date, calendar: Calendar = .current) -> [Date] {
        let moments = snapshot.doseMoments(after: now, calendar: calendar) + tracker.moments(after: now)
        return Array(Set(moments + [WatchValueDate.nextChange(after: now, calendar: calendar)])).sorted()
    }
}
