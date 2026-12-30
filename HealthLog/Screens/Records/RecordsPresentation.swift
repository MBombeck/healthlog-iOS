import SwiftUI

// Presentation helpers for the v1.25 structured-records surfaces (Allergies +
// Family history): localized labels for the picker enums + a clamped onset date
// range. Kept separate so the screens stay thin and the labels are testable.

extension AllergyCategory {
    /// Localized display label (`allergy.category.*`).
    var localizedLabel: String {
        switch self {
        case .food: String(localized: "allergy.category.food")
        case .medication: String(localized: "allergy.category.medication")
        case .environment: String(localized: "allergy.category.environment")
        case .biologic: String(localized: "allergy.category.biologic")
        case .other: String(localized: "allergy.category.other")
        }
    }
}

extension AllergyType {
    /// Localized display label (`allergy.type.*`).
    var localizedLabel: String {
        switch self {
        case .allergy: String(localized: "allergy.type.allergy")
        case .intolerance: String(localized: "allergy.type.intolerance")
        }
    }
}

extension AllergySeverity {
    /// Localized display label (`allergy.severity.*`).
    var localizedLabel: String {
        switch self {
        case .mild: String(localized: "allergy.severity.mild")
        case .moderate: String(localized: "allergy.severity.moderate")
        case .severe: String(localized: "allergy.severity.severe")
        case .unknown: String(localized: "allergy.severity.unknown")
        }
    }
}

extension AllergyStatus {
    /// Localized display label (`allergy.status.*`).
    var localizedLabel: String {
        switch self {
        case .active: String(localized: "allergy.status.active")
        case .inactive: String(localized: "allergy.status.inactive")
        case .resolved: String(localized: "allergy.status.resolved")
        case .unknown: String(localized: "allergy.status.unknown")
        }
    }
}

extension FamilyRelationship {
    /// Localized display label (`family.relationship.*`).
    var localizedLabel: String {
        switch self {
        case .mother: String(localized: "family.relationship.mother")
        case .father: String(localized: "family.relationship.father")
        case .sister: String(localized: "family.relationship.sister")
        case .brother: String(localized: "family.relationship.brother")
        case .daughter: String(localized: "family.relationship.daughter")
        case .son: String(localized: "family.relationship.son")
        case .grandmotherMaternal: String(localized: "family.relationship.grandmotherMaternal")
        case .grandfatherMaternal: String(localized: "family.relationship.grandfatherMaternal")
        case .grandmotherPaternal: String(localized: "family.relationship.grandmotherPaternal")
        case .grandfatherPaternal: String(localized: "family.relationship.grandfatherPaternal")
        case .aunt: String(localized: "family.relationship.aunt")
        case .uncle: String(localized: "family.relationship.uncle")
        case .cousin: String(localized: "family.relationship.cousin")
        case .halfSibling: String(localized: "family.relationship.halfSibling")
        case .other: String(localized: "family.relationship.other")
        }
    }
}

/// What the record list rows say: one detail line of side facts, and at most
/// one status. Plain strings, so the rows stay two lines and testable.
enum RecordsRowContent {
    /// Type, category and severity of an allergy, in that order. A severity
    /// this build does not know is left out rather than guessed.
    static func allergyDetailParts(_ record: AllergyDTO) -> [String?] {
        let severity = record.severity.flatMap { $0 == .unknown ? nil : $0.localizedLabel }
        return [record.type.localizedLabel, record.category.localizedLabel, severity]
    }

    /// The status of a record that no longer applies; an active one says
    /// nothing, because that is what the list is for.
    static func allergyStatus(_ record: AllergyDTO) -> String? {
        record.status == .active ? nil : record.status.localizedLabel
    }

    /// The relative and, when known, the age at onset.
    static func familyDetailParts(_ record: FamilyHistoryEntryDTO) -> [String?] {
        let age = record.ageAtOnset.map { String(format: String(localized: "familyHistory.row.ageAtOnset"), $0) }
        return [record.relationship.localizedLabel, age]
    }
}

/// Shared date helpers for the records editor onset pickers.
enum RecordsDateFormat {
    /// The onset as it goes on the wire. With `records.date-only-input`
    /// (server 1.50.0) the picked day's `YYYY-MM-DD`, unclamped: the server
    /// allows today in the profile's zone. Without it ``onsetInstant(for:now:)``.
    static func onsetWireValue(
        for day: CalendarDay,
        dateOnly: Bool = DateOnlyInput.isOpen(),
        now: Date = .now
    ) -> String {
        dateOnly ? day.key : onsetInstant(for: day, now: now)
    }

    /// The onset day as **noon UTC** of that day, the instant whose date is the
    /// same in every zone; local midnight was the day before west of UTC.
    ///
    /// The server does not clamp: it refuses an instant more than five
    /// minutes ahead (`validateEntryInstant`), so noon UTC of today failed
    /// every morning before 13:05 in Berlin winter time. The instant is
    /// therefore never later than `now`.
    static func onsetInstant(for day: CalendarDay, now: Date = .now) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .gmt
        return formatter.string(from: min(day.anchor.addingTimeInterval(12 * 3600), now))
    }

    /// Medium date (e.g. "Jun 10, 2026") from an ISO-8601 instant. Falls back to
    /// the raw string if unparseable. Routes through ``HLDateFormat`` so the field
    /// order honours the user's date-format preference.
    static func mediumDate(_ raw: String) -> String {
        if let date = WireDate.instant(raw) {
            return HLDateFormat.date(date, style: .abbreviated)
        }
        return raw
    }
}
