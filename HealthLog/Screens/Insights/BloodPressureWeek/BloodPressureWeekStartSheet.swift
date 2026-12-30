import SwiftUI

/// **Starting a blood pressure week** (#308): the first day and the two
/// reminders, with the instruction the week stands on. The same sheet from
/// "Advanced" on the blood pressure page and from the ask on Home.
struct BloodPressureWeekStartSheet: View {
    /// Starts the week; `true` once one runs.
    let onStart: @MainActor (BloodPressureWeekStart, IdempotencyKey) async -> Bool

    @State private var draft = BloodPressureWeekStart()
    /// One key per answer, so a repeated tap cannot start two weeks.
    @State private var idempotencyKey = IdempotencyKey()
    @State private var hasFailed = false
    @State private var measuredHeight: CGFloat?

    var body: some View {
        HLSheetScaffold(
            "bpWeek.title",
            size: .formMeasured(height: measuredHeight),
            action: .confirm("bpWeek.start") { await start() }
        ) {
            Form {
                daySection
                reminderSection
                if hasFailed {
                    Section { HLFormErrorText(String(localized: "Save failed. Please try again.")) }
                        .hlFormRowSurface()
                }
            }
            .hlPageMargins()
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                HLSheet.formHeight(contentHeight: geometry.contentSize.height, topInset: geometry.contentInsets.top)
            } action: { _, height in
                measuredHeight = height
            }
            .accessibilityIdentifier("bpWeek.startSheet")
        }
        .onChange(of: draft) { _, _ in
            idempotencyKey = IdempotencyKey()
            hasFailed = false
        }
    }

    private var daySection: some View {
        Section {
            HLAdaptiveSegmentedPicker(
                "bpWeek.firstDay",
                selection: $draft.startDay,
                labels: ["Today", "bpWeek.tomorrow"],
                values: BloodPressureWeekStart.FirstDay.allCases
            ) {
                Text("Today").tag(BloodPressureWeekStart.FirstDay.today)
                Text("bpWeek.tomorrow").tag(BloodPressureWeekStart.FirstDay.tomorrow)
            }
            .accessibilityIdentifier("bpWeek.firstDay")
        } header: {
            HLSectionHeader("bpWeek.firstDay")
        } footer: {
            Text("bpWeek.instruction")
        }
        .hlFormRowSurface()
    }

    private var reminderSection: some View {
        Section {
            HLSettingsToggleRow(
                title: "bpWeek.reminders",
                description: nil,
                isOn: $draft.reminders,
                accessibilityID: "bpWeek.reminders"
            )
            if draft.reminders {
                HLFormPicker(
                    "insights.bpTimeOfDay.part.morning",
                    selection: $draft.morningHour,
                    options: BloodPressureWeekStart.morningHours,
                    label: hour
                )
                HLFormPicker(
                    "insights.bpTimeOfDay.part.evening",
                    selection: $draft.eveningHour,
                    options: BloodPressureWeekStart.eveningHours,
                    label: hour
                )
            }
        } footer: {
            Text("bpWeek.beforeTablets")
        }
        .hlFormRowSurface()
    }

    private func hour(_ hour: Int) -> Text {
        Text(verbatim: HLTimeFormat.clock(minutesAfterMidnight: hour * 60))
    }

    private func start() async -> Bool {
        hasFailed = false
        let runs = await onStart(draft, idempotencyKey)
        hasFailed = !runs
        return runs
    }
}
