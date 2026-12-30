import Foundation

/// **`GET /api/medications/{id}/schedule-revisions`** (server v1.16.5, #283).
///
/// Every change of a plan closes the one before it: the server keeps its times
/// and from when to when it held, and grades the doses of that time by it.
public struct MedicationPlanHistory: Codable, Sendable, Equatable {
    /// Closed plans, newest first.
    public let revisions: [Revision]

    public init(revisions: [Revision]) {
        self.revisions = revisions
    }

    /// One closed plan.
    public struct Revision: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let validFrom: Date
        public let validUntil: Date
        /// Empty for a stretch without a plan (as needed, or not tracked).
        public let entries: [Entry]

        public init(id: String, validFrom: Date, validUntil: Date, entries: [Entry]) {
            self.id = id
            self.validFrom = validFrom
            self.validUntil = validUntil
            self.entries = entries
        }
    }

    /// One row of a closed plan.
    public struct Entry: Codable, Sendable, Equatable {
        public let timesOfDay: [String]
        public let dose: String?
        /// How often it held; `nil` from a server before 1.51.0
        /// (`medication.schedule-revision-rhythm`), which leaves it out. That
        /// is "not known", never "daily".
        public let rhythm: Rhythm?

        public init(timesOfDay: [String], dose: String?, rhythm: Rhythm? = nil) {
            self.timesOfDay = timesOfDay
            self.dose = dose
            self.rhythm = rhythm
        }

        private enum CodingKeys: String, CodingKey { case timesOfDay, dose, rrule }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            timesOfDay = try c.decode([String].self, forKey: .timesOfDay)
            dose = try c.decodeIfPresent(String.self, forKey: .dose)
            // The fields come together or not at all.
            rhythm = c.contains(.rrule) ? try? Rhythm(from: decoder) : nil
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(timesOfDay, forKey: .timesOfDay)
            try c.encodeIfPresent(dose, forKey: .dose)
            try rhythm?.encode(to: encoder)
        }
    }

    /// The rhythm of a row in the fields a schedule has (#283).
    public struct Rhythm: Codable, Sendable, Equatable {
        public let scheduleType: String?
        public let rrule: String?
        public let rollingIntervalDays: Int?
        public let daysOfWeek: String?
        public let cyclicOnWeeks: Int?
        public let cyclicOffWeeks: Int?
        /// Whether a rhythm is stored that nobody can read. Only `false` makes
        /// a row without any rhythm field a daily one.
        public let rhythmUnreadable: Bool?

        public init(
            scheduleType: String? = nil,
            rrule: String? = nil,
            rollingIntervalDays: Int? = nil,
            daysOfWeek: String? = nil,
            cyclicOnWeeks: Int? = nil,
            cyclicOffWeeks: Int? = nil,
            rhythmUnreadable: Bool? = nil
        ) {
            self.scheduleType = scheduleType
            self.rrule = rrule
            self.rollingIntervalDays = rollingIntervalDays
            self.daysOfWeek = daysOfWeek
            self.cyclicOnWeeks = cyclicOnWeeks
            self.cyclicOffWeeks = cyclicOffWeeks
            self.rhythmUnreadable = rhythmUnreadable
        }

        private enum CodingKeys: String, CodingKey {
            case scheduleType, rrule, rollingIntervalDays, daysOfWeek, cyclicOnWeeks, cyclicOffWeeks, rhythmUnreadable
        }

        /// `null` in every field, written out, so the row still reads as one
        /// that named its rhythm.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(scheduleType, forKey: .scheduleType)
            try c.encode(rrule, forKey: .rrule)
            try c.encode(rollingIntervalDays, forKey: .rollingIntervalDays)
            try c.encode(daysOfWeek, forKey: .daysOfWeek)
            try c.encode(cyclicOnWeeks, forKey: .cyclicOnWeeks)
            try c.encode(cyclicOffWeeks, forKey: .cyclicOffWeeks)
            try c.encodeIfPresent(rhythmUnreadable, forKey: .rhythmUnreadable)
        }
    }
}
