import SwiftUI

/// The second reading of the blood pressure week (#308): after the first
/// one is saved the sheet stays open for it, with one line that says when. No
/// clock and no countdown; closing the sheet is as easy as ever.
extension MeasureSheetView {
    @ViewBuilder
    var secondReadingLine: some View {
        if secondReading != nil {
            Text("bpWeek.second")
                .hlText(.prose)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("measure-sheet.second-reading")
        }
    }

    /// The time the reading is filed under, fixed with the first attempt to
    /// save it: "Try again" files the same reading, not a second one.
    func fixReadingTime() -> Date {
        guard secondReading != nil else { return recordedAt }
        let time = BloodPressureWeekFollowUp.fixTime(
            chosen: &recordedAt,
            prefilled: &secondReadingPrefill,
            first: firstReadingAt,
            now: .now
        )
        recordedAtBound = max(recordedAtBound, time)
        return time
    }

    /// Learns while the person types whether a week has begun, so a save
    /// without one goes on at once. Nothing is asked of a server without the
    /// week or for another kind.
    func lookForRunningWeek() async {
        guard !weekIsRunning, let service = weekService(for: kind) else { return }
        weekIsRunning = await BloodPressureWeekFollowUp.isRunning(service)
    }

    /// Whether the week waits for a second reading now that one of `kind` is
    /// saved. Without a running week it is `nil` at once and the sheet goes on
    /// as before.
    func secondReadingStep(after kind: MetricKind) async -> BloodPressureWeek.NextStep? {
        guard weekIsRunning, let service = weekService(for: kind) else { return nil }
        isAskingForStep = true
        defer { isAskingForStep = false }
        return await BloodPressureWeekFollowUp.step(from: service)
    }

    private func weekService(for kind: MetricKind) -> BloodPressureWeekRepository? {
        guard BloodPressureWeekGate.isOpen(kind: kind, featureKeys: ServerFeatureKeys.storedValue()) else { return nil }
        return appContainer.map { BloodPressureWeekRepository(api: $0.api) }
    }

    /// Empty fields for the second reading, at the time it is taken.
    func stayForSecondReading(_ step: BloodPressureWeek.NextStep) {
        let now = Date.now
        firstReadingAt = recordedAt
        secondReading = step
        kind = .bloodPressure
        recordedAtBound = now
        recordedAt = now
        secondReadingPrefill = now
        primaryFocused = true
    }
}
