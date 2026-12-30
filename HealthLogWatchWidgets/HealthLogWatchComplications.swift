import SwiftUI
import WidgetKit

// MARK: - HealthLog watch complications

//
// **Watch-face complications.**
// Glanceable next-due dose + today's compliance on the watch face; "My rings",
// "My value" and "My overview" have files of their own (`WatchRingsWidget.swift`,
// `MyValueComplication.swift`, `WatchOverviewWidget.swift`). Each reads the
// `WatchSnapshot` the watch app persists into the shared App Group container
// (`WatchSnapshotStore`), which the app keeps fresh from the phone's
// WatchConnectivity push — so the complications are offline-safe and never do a
// network round-trip. What they draw are the blocks the iPhone draws
// (`HealthLog/WidgetShared/WidgetBlocks.swift`), filled by `WatchWidgetContent`.

@main
struct HealthLogWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NextDoseComplication()
        WatchRingsWidget()
        MyValueComplication()
        WatchOverviewWidget()
        // #368 — the card at dose time, and the controls (#371).
        if #available(watchOS 26.0, *) {
            DoseNowCard()
            WatchLogControl()
            WatchMedicationsControl()
        }
    }
}

// MARK: - Deep links (open the WATCH app to the matching tab)

enum WatchComplicationDeepLink {
    static let nextDose = URL(string: "healthlog://medications")
}
