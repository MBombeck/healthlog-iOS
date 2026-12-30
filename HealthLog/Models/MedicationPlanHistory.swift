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

    /// One row of a closed plan. **Open question to the server (#283):**
    /// the answer leaves the rhythm out (daily, Mondays, every two weeks), so
    /// the list can name the times but not how often.
    public struct Entry: Codable, Sendable, Equatable {
        public let timesOfDay: [String]
        public let dose: String?

        public init(timesOfDay: [String], dose: String?) {
            self.timesOfDay = timesOfDay
            self.dose = dose
        }
    }
}
