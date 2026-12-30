import Foundation

/// **Server 1.50.0 (#200)**: `GET /api/insights/context`, what happened
/// around a metric (`ChartContext` in the OpenAPI document).
///
/// The marks a metric chart draws over its line: medication starts, stops,
/// dose changes, pauses and resumptions, acute illness episodes and the
/// phases of the observed cycles. The server reads them from the same rows as
/// the timeline lanes and cuts them to the record's local days, so the app
/// draws what it gets and never derives a mark from the medication or illness
/// lists. A part whose module is off or whose section is not shared arrives
/// as an empty list.
///
/// Every date stays the `YYYY-MM-DD` key the server sent: a calendar day of
/// the record, read in the profile zone (``ProfileDay``), never an instant.
public struct ChartContext: Decodable, Sendable, Equatable {
    /// Today in the record's zone; an open illness runs up to it.
    public let today: String
    /// Oldest first.
    public let medications: [ChartContextMedicationMark]
    /// Acute episodes only, oldest first.
    public let illnesses: [ChartContextIllnessSpan]
    /// The observed cycles, the open one up to `today`, no forecast.
    public let cyclePhases: [ChartContextCyclePhase]
    /// The days the person's watch sent a hypertension notification. Not part
    /// of the server's answer: the blood pressure page adds them from the
    /// device notifications (``adding(hypertensionNoticesFrom:to:today:timeZone:)``).
    public let hypertensionNotices: [ChartContextHypertensionNotice]

    public init(
        today: String,
        medications: [ChartContextMedicationMark] = [],
        illnesses: [ChartContextIllnessSpan] = [],
        cyclePhases: [ChartContextCyclePhase] = [],
        hypertensionNotices: [ChartContextHypertensionNotice] = []
    ) {
        self.today = today
        self.medications = medications
        self.illnesses = illnesses
        self.cyclePhases = cyclePhases
        self.hypertensionNotices = hypertensionNotices
    }

    /// `context` with the hypertension notifications among `events`, each on
    /// its day in the profile zone. Without any the context stays as it is; a
    /// server without the context route still gets the marks.
    public static func adding(
        hypertensionNoticesFrom events: [RhythmEventsDTO.Event],
        to context: ChartContext?,
        today: Date = .now,
        timeZone: TimeZone = ProfileDay.timeZone
    ) -> ChartContext? {
        let notices = events
            .filter { $0.type == "HYPERTENSION_EVENT" }
            .sorted { $0.occurredAt < $1.occurredAt }
            .map { ChartContextHypertensionNotice(id: $0.id, date: ProfileDay.key(for: $0.occurredAt, timeZone: timeZone)) }
        guard !notices.isEmpty else { return context }
        return ChartContext(
            today: context?.today ?? ProfileDay.key(for: today, timeZone: timeZone),
            medications: context?.medications ?? [],
            illnesses: context?.illnesses ?? [],
            cyclePhases: context?.cyclePhases ?? [],
            hypertensionNotices: notices
        )
    }

    private enum CodingKeys: String, CodingKey { case today, medications, illnesses, cyclePhases }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        today = try c.decode(String.self, forKey: .today)
        // One row this build cannot read (a newer kind or phase) drops alone;
        // the rest of the marks still draw.
        medications = try (c.decodeIfPresent([Lossy<ChartContextMedicationMark>].self, forKey: .medications) ?? [])
            .compactMap(\.value)
        illnesses = try (c.decodeIfPresent([Lossy<ChartContextIllnessSpan>].self, forKey: .illnesses) ?? [])
            .compactMap(\.value)
        cyclePhases = try (c.decodeIfPresent([Lossy<ChartContextCyclePhase>].self, forKey: .cyclePhases) ?? [])
            .compactMap(\.value)
        hypertensionNotices = []
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) {
            value = try? Value(from: decoder)
        }
    }
}

/// One medication change on its day.
public struct ChartContextMedicationMark: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case start, stop, doseChange, pause, resume
    }

    /// Unique within the answer.
    public let id: String
    public let medicationId: String
    public let kind: Kind
    /// `YYYY-MM-DD`, a day of the record.
    public let date: String
    /// A start with no stated start date: the day of the first logged dose
    /// stands in.
    public let estimated: Bool
    public let name: String
    /// The dose from this day, on a start or a dose change. A dose change on
    /// the start day arrives folded into the start as its dose.
    public let dose: String?
    /// The record's web page (`/medications/{id}`, a dose change
    /// `/medications/{id}?tab=history`).
    public let href: String

    public init(
        id: String,
        medicationId: String,
        kind: Kind,
        date: String,
        estimated: Bool = false,
        name: String,
        dose: String? = nil,
        href: String
    ) {
        self.id = id
        self.medicationId = medicationId
        self.kind = kind
        self.date = date
        self.estimated = estimated
        self.name = name
        self.dose = dose
        self.href = href
    }
}

/// One acute illness episode, `end` inclusive, `nil` while it is open.
public struct ChartContextIllnessSpan: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let start: String
    public let end: String?
    public let label: String
    /// `/illness/{id}`.
    public let href: String

    public init(id: String, start: String, end: String?, label: String, href: String) {
        self.id = id
        self.start = start
        self.end = end
        self.label = label
        self.href = href
    }
}

/// A hypertension notification of the person's watch, on its day.
public struct ChartContextHypertensionNotice: Sendable, Equatable, Identifiable {
    public let id: String
    /// `YYYY-MM-DD` in the profile zone.
    public let date: String

    public init(id: String, date: String) {
        self.id = id
        self.date = date
    }
}

/// One phase of an observed cycle, `end` inclusive.
public struct ChartContextCyclePhase: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable, CaseIterable {
        case menstrual = "MENSTRUAL"
        case follicular = "FOLLICULAR"
        case ovulatory = "OVULATORY"
        case luteal = "LUTEAL"
    }

    public let phase: Phase
    public let start: String
    public let end: String

    public init(phase: Phase, start: String, end: String) {
        self.phase = phase
        self.start = start
        self.end = end
    }
}
