import Foundation

/// **A medication's schedule rows as the server stores them** (#283).
///
/// `PUT /api/medications/{id}` replaces every row, and the app's own model of
/// a row (``ScheduleEntry``) keeps less than the server does: a rule such as
/// `BYMONTHDAY=1,15` reads as "the 1st". A plan with several rhythms is
/// therefore edited on the rows themselves: the changed one is written anew,
/// every other one goes back exactly as it came.
struct MedicationPlanRows: Equatable {
    let medicationID: String
    var rows: [MedicationScheduleDTO]
    /// Intake tracking is off: the rows are kept for information, and the
    /// server takes new ones only from a write that names `trackIntake`.
    let isRecord: Bool

    /// Every row can be sent back as it is. A row of a type this build cannot
    /// name could not, so such a plan stays read-only.
    var canBeReplaced: Bool {
        !rows.isEmpty && rows.allSatisfy { $0.scheduleType != .unknown }
    }

    init(medicationID: String, rows: [MedicationScheduleDTO], isRecord: Bool) {
        self.medicationID = medicationID
        self.rows = rows
        self.isRecord = isRecord
    }

    init(_ wire: MedicationWireDTO) {
        let isRecord = wire.trackIntake == false
        self.init(
            medicationID: wire.id,
            rows: (isRecord ? wire.recordedSchedules : wire.schedules) ?? [],
            isRecord: isRecord
        )
    }
}

/// One row of the replacing PUT (`MedicationScheduleInput`). The read names
/// the old weekday filter as text (`"i2;1,3"`), the write takes it as numbers
/// and an interval, so a row read is not a row to send.
struct MedicationPlanRowInput: Encodable, Equatable {
    let row: MedicationScheduleDTO

    private enum CodingKeys: String, CodingKey {
        case windowStart, windowEnd, label, dose, unitsPerDose, daysOfWeek, intervalWeeks, timesOfDay
        case rrule, rollingIntervalDays, reminderGraceMinutes, scheduleType, cyclicOnWeeks, cyclicOffWeeks, doseWindows
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(row.windowStart, forKey: .windowStart)
        try container.encode(row.windowEnd ?? row.windowStart, forKey: .windowEnd)
        try container.encodeIfPresent(row.label, forKey: .label)
        try container.encodeIfPresent(row.dose, forKey: .dose)
        try container.encodeIfPresent(row.unitsPerDose, forKey: .unitsPerDose)
        if let stored = row.daysOfWeek, !stored.isEmpty {
            let recurrence = MedicationScheduleRecurrence.parse(stored)
            try container.encode(recurrence.daysOfWeek, forKey: .daysOfWeek)
            try container.encode(recurrence.intervalWeeks, forKey: .intervalWeeks)
        }
        try container.encodeIfPresent(row.timesOfDay, forKey: .timesOfDay)
        try container.encodeIfPresent(row.rrule, forKey: .rrule)
        try container.encodeIfPresent(row.rollingIntervalDays, forKey: .rollingIntervalDays)
        try container.encodeIfPresent(row.reminderGraceMinutes, forKey: .reminderGraceMinutes)
        try container.encodeIfPresent(row.scheduleType, forKey: .scheduleType)
        try container.encodeIfPresent(row.cyclicOnWeeks, forKey: .cyclicOnWeeks)
        try container.encodeIfPresent(row.cyclicOffWeeks, forKey: .cyclicOffWeeks)
        try container.encodeIfPresent(row.doseWindows, forKey: .doseWindows)
    }
}

/// The body of the replace: the rows, and `trackIntake: false` for a record
/// (an unnamed one makes the server keep the old rows).
struct MedicationPlanReplaceBody: Encodable, Equatable {
    let schedules: [MedicationPlanRowInput]
    let trackIntake: Bool?

    init(_ plan: MedicationPlanRows) {
        schedules = plan.rows.map(MedicationPlanRowInput.init)
        trackIntake = plan.isRecord ? false : nil
    }
}

/// Both calls are interactive and **never queued**: a replace replayed later
/// would write the rows of an older day over a plan changed meanwhile.
extension MedicationsRepository {
    func planRows(id: String) async throws -> MedicationPlanRows {
        let request: APIRequest<MedicationWireDTO> = .get("/api/medications/\(id)")
        return try await MedicationPlanRows(api.send(request))
    }

    /// Replaces the plan and answers with the medication as it is now and its
    /// rows. The server closes the plan so far as an entry of the history.
    func replacePlan(_ plan: MedicationPlanRows) async throws -> (medication: Medication, plan: MedicationPlanRows) {
        let request: APIRequest<MedicationWireDTO> = try .put(
            "/api/medications/\(plan.medicationID)",
            body: MedicationPlanReplaceBody(plan),
            idempotencyKey: IdempotencyKey()
        )
        let wire = try await api.send(request)
        return (wire.toDomain(), MedicationPlanRows(wire))
    }
}

extension MedicationsRepository {
    /// The closed plans of a medication.
    func planHistory(id: String) async throws -> MedicationPlanHistory {
        let request: APIRequest<MedicationPlanHistory> = .get("/api/medications/\(id)/schedule-revisions")
        return try await api.send(request)
    }
}
