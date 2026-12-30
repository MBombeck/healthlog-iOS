import SwiftUI

/// **Once, for whoever paired a blood pressure monitor over Bluetooth**
/// (#316): the pairing is gone and new readings come through Apple Health.
/// The start page's one notice (``HomeNoticeCard``); the button and the swipe
/// both put it away for good. The button opens the page with the three steps
/// where the app reads Apple Health, and only closes on the iPad.
///
/// Before that, and also once: readings the monitor sent that nobody saved, or
/// that were discarded (``RetiredCuffHandover`` cannot tell). The question
/// shows them and stays until it is answered.
struct RetiredCuffNoticeCard: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.appContainer) private var container
    @Environment(\.deviceProfile) private var deviceProfile
    @Environment(\.unitPreferences) private var units
    /// Read once: only an older version ever set it.
    @State private var paired = UserDefaults.standard.bool(forKey: RetiredCuffHandover.everPairedKey)
    @AppStorage(RetiredCuffHandover.handedOverKey) private var handedOver = false

    var body: some View {
        if let container, !container.retiredCuffQuestionStore.readings.isEmpty {
            let question = container.retiredCuffQuestionStore
            HomeNoticeCard(
                ask: Self.question(about: question.readings, units: units),
                isPending: question.isSaving,
                onAction: { Task { await container.saveRetiredCuffReadings() } },
                onSecondary: { container.discardRetiredCuffReadings() }
            )
        } else if let container, container.retiredCuffQuestionStore.asksWhose {
            HomeNoticeCard(
                ask: Self.whoseQuestion(),
                onAction: { Task { await container.claimRetiredCuffReadings() } },
                onSecondary: { container.declineRetiredCuffReadings() }
            )
        } else if paired, !DemoMode.isActive {
            let offersPath = TodayLayout.showsAppleHealthCards(deviceProfile)
            HomeNoticeCard(
                ask: Self.ask(handedOver: handedOver, offersPath: offersPath),
                onAction: {
                    close()
                    if offersPath { router.requestVendorMonitor() }
                },
                onHide: close
            )
        }
    }

    private func close() {
        UserDefaults.standard.removeObject(forKey: RetiredCuffHandover.everPairedKey)
        UserDefaults.standard.removeObject(forKey: RetiredCuffHandover.handedOverKey)
        paired = false
    }

    /// Before anything is shown to an account that may not be the one that
    /// used the monitor (``RetiredCuffOwner``): no value, no time, no number.
    static func whoseQuestion() -> DailyAsk {
        .notice(
            "retired_cuff_whose",
            title: String(localized: "retiredCuff.whose.title"),
            line: String(localized: "retiredCuff.whose.body"),
            actionKey: "daily.action.open",
            secondaryKey: "admin.pushRelay.question.no",
            stays: true
        )
    }

    /// The newest three with their time, so the person knows whose they are;
    /// a number stands for the rest.
    static func question(about readings: [RetiredCuffReading], units: UnitPreferences) -> DailyAsk {
        let shown = 3
        var values = readings.suffix(shown).reversed().map { reading in
            let value = MetricValueFormatter.formattedValue(reading.bloodPressureCopy, units: units)
            return "\(value) (\(HLDateFormat.current().formatDateTime(reading.recordedAt, style: .numeric)))"
        }.joined(separator: ", ")
        if readings.count > shown { values += " +\(readings.count - shown)" }
        return .notice(
            "retired_cuff_question",
            title: String(localized: "retiredCuff.question.title"),
            line: String(localized: "retiredCuff.question.body \(values)"),
            actionKey: "daily.action.save",
            secondaryKey: "daily.action.discard",
            stays: true
        )
    }

    static func ask(handedOver: Bool, offersPath: Bool) -> DailyAsk {
        .notice(
            "retired_cuff",
            title: String(localized: "retiredCuff.notice.title"),
            line: handedOver
                ? String(localized: "retiredCuff.notice.handedOver")
                : String(localized: "retiredCuff.notice.body"),
            actionKey: offersPath ? "daily.action.open" : "daily.action.ok"
        )
    }
}
