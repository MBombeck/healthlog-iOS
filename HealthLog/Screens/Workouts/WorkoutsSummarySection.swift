import SwiftUI

/// The summary on top of the workouts page (server 1.50, #203): this
/// month in the measure the person chose, and under it the served `change`
/// against their usual as one quiet line. One row, no colour: the web keeps
/// the calendar, the app the figure (Alex: ruhig statt voll).
struct WorkoutsSummarySection: View {
    let measure: WorkoutsSummaryLayout.Measure
    let figure: ActivityCalendarSummary.Comparison?

    var body: some View {
        Section {
            let change = WorkoutsSummaryText.change(figure?.change)
            HLRow(
                title: Text(WorkoutsSummaryText.title(measure)),
                detail: change.map { Text($0) },
                value: Text(WorkoutsSummaryText.value(figure?.value))
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("workouts.summary")
        } header: {
            Text("This month")
                .textCase(nil)
        }
        .hlFormRowSurface()
    }
}

/// The summary's words and numbers, pure so tests read them without a view.
enum WorkoutsSummaryText {
    /// The row title: the measure; the load is the month's mean.
    static func title(_ measure: WorkoutsSummaryLayout.Measure) -> String {
        switch measure {
        case .steps, .unknown: String(localized: "workouts.summary.measure.steps")
        case .activeMinutes: String(localized: "workouts.summary.measure.activeMinutes")
        case .load: String(localized: "workouts.summary.measure.loadMean")
        }
    }

    /// The measure as the settings menu names it.
    static func choice(_ measure: WorkoutsSummaryLayout.Measure) -> String {
        switch measure {
        case .steps, .unknown: String(localized: "workouts.summary.measure.steps")
        case .activeMinutes: String(localized: "workouts.summary.measure.activeMinutes")
        case .load: String(localized: "workouts.summary.measure.load")
        }
    }

    /// The served value as a whole number, or the one placeholder.
    static func value(_ value: Double?, locale: Locale = .current) -> String {
        guard let value, value.isFinite else { return HLValueFormat.placeholder }
        return HLNumberFormat.decimal(value.rounded(), fractionDigits: 0, locale: locale)
    }

    /// `change` exactly as served (a signed fraction), never derived from
    /// the other figures. nil when the server has none.
    static func change(_ change: Double?, locale: Locale = .current) -> String? {
        guard let change, change.isFinite else { return nil }
        let percent = HLNumberFormat.percentValue(ofFraction: abs(change))
        guard percent != 0 else { return String(localized: "workouts.summary.change.same") }
        let text = HLNumberFormat.percent(percent, locale: locale)
        return change > 0
            ? String(localized: "workouts.summary.change.above \(text)")
            : String(localized: "workouts.summary.change.below \(text)")
    }
}
