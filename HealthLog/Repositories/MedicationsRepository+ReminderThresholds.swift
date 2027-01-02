import Foundation

/// **#303** — the operator's late / missed thresholds
/// (`GET /api/settings/reminder-thresholds`, record auth `read medications`).
public extension MedicationsRepository {
    /// How long one ask answers for. The values are an operator setting that
    /// changes rarely; a return to the screen or a foreground must not ask
    /// again (request budget, #204).
    static let reminderThresholdsFreshFor: TimeInterval = 6 * 60 * 60

    /// Reads the thresholds and keeps them in ``MedicationReminderThresholds``
    /// at most once per ``reminderThresholdsFreshFor``. A failed read (offline,
    /// an older server) counts as an ask too and leaves the stored pair, or
    /// the web defaults, in place.
    func refreshReminderThresholds(now: Date = .now) async {
        if let asked = reminderThresholdsAskedAt,
           now.timeIntervalSince(asked) < Self.reminderThresholdsFreshFor { return }
        reminderThresholdsAskedAt = now
        let req: APIRequest<ReminderThresholdsResponse> = .get("/api/settings/reminder-thresholds")
        guard let answer = try? await api.send(req) else { return }
        MedicationReminderThresholds.record(
            lateMinutes: answer.lateMinutes,
            missedMinutes: answer.missedMinutes,
            defaults: capabilityDefaults
        )
    }
}
