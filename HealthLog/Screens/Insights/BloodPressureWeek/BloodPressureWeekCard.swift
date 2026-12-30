import SwiftUI

/// **The card of the blood pressure week** (#308), and the one place its
/// look is decided: seven days by two dots while the week runs, the server's
/// means once it is over. Another
/// design replaces this view and nothing around it.
///
/// No colour: a dot says whether a pair was taken, never how it was.
struct BloodPressureWeekCard: View {
    let week: BloodPressureWeek
    /// Opens the capture sheet for the second reading; `nil` for a reader who
    /// may not write.
    var onCapture: (() -> Void)?

    var body: some View {
        HLCard {
            if week.status == .completed {
                BloodPressureWeekResult(week: week)
            } else {
                VStack(alignment: .leading, spacing: HLSpace.md) {
                    BloodPressureWeekDots(days: week.days, today: week.currentDay)
                    if let onCapture, week.dueStep(at: .now) != nil {
                        secondReading(onCapture)
                    }
                }
            }
        }
    }

    /// The line and the button of an ask on Home: what is due, and the way.
    private func secondReading(_ capture: @escaping () -> Void) -> some View {
        HLAdaptiveStack(spacing: HLSpace.sm) { stacked in
            Text("bpWeek.second")
                .hlText(.rowTitle)
                .fixedSize(horizontal: false, vertical: true)
            if !stacked { Spacer(minLength: 0) }
            HLCompactActionPair(
                primaryTitle: String(localized: "Log"),
                secondaryTitle: nil,
                onPrimary: capture,
                onSecondary: {}
            )
        }
    }
}

// MARK: - Running

/// Seven days, morning over evening. At the accessibility text sizes the
/// days stand one under the other, so every name keeps its room.
struct BloodPressureWeekDots: View {
    let days: [BloodPressureWeek.Day]
    let today: Int?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                byDay
            } else {
                byPart
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("bpWeek.title"))
        .accessibilityValue(Text(verbatim: spoken))
    }

    /// Every line starts with the width of the longer name; the seven days
    /// share the rest.
    private var byPart: some View {
        VStack(spacing: HLSpace.sm) {
            line(nil) { weekday($0) }
            ForEach(BloodPressureWeek.Part.allCases, id: \.self) { part in
                line(part) { BloodPressureWeekDot(state: $0.slot(part).state) }
            }
        }
    }

    private func line(
        _ shown: BloodPressureWeek.Part?,
        @ViewBuilder cell: @escaping (BloodPressureWeek.Day) -> some View
    ) -> some View {
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                ForEach(BloodPressureWeek.Part.allCases, id: \.self) { part in
                    name(part).fixedSize().opacity(part == shown ? 1 : 0)
                }
            }
            .padding(.trailing, HLSpace.sm)
            ForEach(days) { day in
                cell(day).frame(maxWidth: .infinity)
            }
        }
    }

    private var byDay: some View {
        Grid(alignment: .leading, horizontalSpacing: HLSpace.md, verticalSpacing: HLSpace.sm) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                ForEach(BloodPressureWeek.Part.allCases, id: \.self) { name($0) }
            }
            ForEach(days) { day in
                GridRow {
                    weekday(day)
                    ForEach(BloodPressureWeek.Part.allCases, id: \.self) { part in
                        BloodPressureWeekDot(state: day.slot(part).state)
                    }
                }
            }
        }
    }

    /// Today's name stands in the content ink.
    private func weekday(_ day: BloodPressureWeek.Day) -> some View {
        Text(verbatim: BloodPressureWeekWording.weekday(day, abbreviated: true))
            .hlText(.rowSubtitle)
            .fontWeight(day.dayIndex == today ? .semibold : nil)
            .foregroundStyle(day.dayIndex == today ? HLText.primary : HLText.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private func name(_ part: BloodPressureWeek.Part) -> some View {
        Text(verbatim: BloodPressureWeekWording.part(part))
            .hlText(.note)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var spoken: String {
        BloodPressureWeek.Part.allCases
            .map { "\(BloodPressureWeekWording.part($0)): \(BloodPressureWeekWording.spokenRow($0, days: days))" }
            .joined(separator: ". ")
    }
}

/// One dot: full for the pair, half for one reading, a strong ring for the
/// one that is due, a faint one for what is still to come, a dash for a slot
/// that passed. The form alone tells them apart.
struct BloodPressureWeekDot: View {
    let state: BloodPressureWeek.Slot.State

    var body: some View {
        Image(systemName: Self.symbol(state))
            .font(.hlIcon(HLIconSize.lg))
            .fontWeight(state == .open ? .semibold : .regular)
            .foregroundStyle(ink)
            .accessibilityHidden(true)
    }

    nonisolated static func symbol(_ state: BloodPressureWeek.Slot.State) -> String {
        switch state {
        case .upcoming, .open: "circle"
        case .one: "circle.lefthalf.filled"
        case .complete: "circle.fill"
        case .missed: "minus"
        }
    }

    private var ink: Color {
        switch state {
        case .upcoming: HLText.tertiary
        case .missed: HLText.secondary
        case .open, .one, .complete: HLText.primary
        }
    }
}

// MARK: - Result

/// The server's means of a finished week, and beside them the value for
/// readings at home. The two stand under each other without a word on how
/// they compare.
struct BloodPressureWeekResult: View {
    let week: BloodPressureWeek

    @Environment(\.unitPreferences) private var units

    private var summary: BloodPressureWeek.Summary {
        week.summary
    }

    /// Twelve counted readings are not enough when eight of them are from the
    /// mornings, so the sentence names what each half of the day needs.
    private var tooFew: Text {
        summary.minPartReadings.map { Text("bpWeek.tooFew.parts \($0)") } ?? Text("bpWeek.tooFew \(summary.minReadings)")
    }

    /// The value for readings at home with its sources. Beside a mean only:
    /// alone it would be a limit without a value.
    private var reference: BloodPressureWeekWording.CitedReference? {
        summary.overall.systolic == nil ? nil : BloodPressureWeekWording.citedReference(summary.reference)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            if let overall = BloodPressureWeekWording.pair(summary.overall, units: units) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("bpWeek.mean")
                        .hlText(.tileLabel)
                    HStack(alignment: .firstTextBaseline, spacing: HLSpace.xxs) {
                        Text(verbatim: overall)
                            .hlText(.tileValue)
                        Text(verbatim: units.bloodPressure.unitSuffix)
                            .hlText(.valueUnit)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("bpWeek.result.mean")
            } else {
                tooFew
                    .hlText(.prose)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("bpWeek.result.tooFew")
            }
            HLFactGroup {
                if let morning = BloodPressureWeekWording.pair(summary.morning, units: units) {
                    HLFactRow("insights.bpTimeOfDay.part.morning", value: morning)
                }
                if let evening = BloodPressureWeekWording.pair(summary.evening, units: units) {
                    HLFactRow("insights.bpTimeOfDay.part.evening", value: evening)
                }
                if let pulse = summary.pulse {
                    HLFactRow("Pulse", value: String(localized: "insights.ecg.meta.bpmValue \(pulse)"))
                }
                HLFactRow(
                    "bpWeek.counted",
                    value: String(localized: "bpWeek.counted.value \(week.progress.countedReadings) \(week.progress.plannedReadings)")
                )
                if let reference {
                    HLFactRow("bpWeek.reference", value: BloodPressureWeekWording.pair(
                        systolic: reference.value.systolic,
                        diastolic: reference.value.diastolic,
                        units: units
                    ))
                }
            }
            if let reference {
                HLSourcesLink(topic: reference.topic)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
    #Preview("Blood pressure week") {
        HLPage {
            if let running = BloodPressureWeekFixtures.week(.running) {
                BloodPressureWeekCard(week: running) {}
            }
            if let finished = BloodPressureWeekFixtures.week(.finished) {
                BloodPressureWeekCard(week: finished)
            }
        }
    }
#endif
