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
    /// The valid onset range the server accepts: 1900-01-01 … today. Clamping
    /// the `DatePicker` to this range avoids a round-trip `422 allergy.invalid`
    /// (the server rejects future / pre-1900 days — INV-B caveat). Computed on
    /// every read: a range fixed at launch shut out the new day after midnight.
    static var onsetRange: ClosedRange<Date> {
        var comps = DateComponents()
        comps.year = 1900
        comps.month = 1
        comps.day = 1
        comps.timeZone = TimeZone(identifier: "UTC")
        let lower = Calendar(identifier: .gregorian).date(from: comps) ?? Date(timeIntervalSince1970: 0)
        return lower ... Date.now
    }

    /// The onset as it goes on the wire. With `records.date-only-input`
    /// (server 1.50.0) the picked day's `YYYY-MM-DD`, unclamped: the server
    /// allows today in the profile's zone. Without it ``onsetInstant(forDay:calendar:now:)``.
    static func onsetWireValue(
        forDay day: Date,
        dateOnly: Bool = DateOnlyInput.isOpen(),
        calendar: Calendar = .current,
        now: Date = .now
    ) -> String {
        dateOnly
            ? CalendarDate.key(forPicked: day, calendar: calendar)
            : onsetInstant(forDay: day, calendar: calendar, now: now)
    }

    /// Encode a user-picked onset DAY as a stable, day-anchored ISO-8601
    /// instant: **noon UTC** of the picked calendar day (read in the user's local
    /// calendar). The onset is a DATE, not a moment; encoding local-midnight via a
    /// UTC formatter (the old path) rolled the stored day BACK one calendar day for
    /// users west of UTC (and forward for users far east), silently smearing a
    /// clinical onset date. Anchoring at noon UTC keeps the date identical in every
    /// timezone.
    ///
    /// The server does not clamp: it refuses an instant more than five
    /// minutes ahead (`validateEntryInstant`), so noon UTC of today failed
    /// every morning before 13:05 in Berlin winter time. The instant is
    /// therefore never later than `now`.
    static func onsetInstant(forDay day: Date, calendar: Calendar = .current, now: Date = .now) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: day)
        var utc = DateComponents()
        utc.year = comps.year
        utc.month = comps.month
        utc.day = comps.day
        utc.hour = 12
        var gregorianUTC = Calendar(identifier: .gregorian)
        gregorianUTC.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let anchored = min(gregorianUTC.date(from: utc) ?? day, now)
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return formatter.string(from: anchored)
    }

    /// The day the onset picker shows for a stored onset: the calendar date
    /// the stored instant stands for (``CalendarDate``), as noon in the
    /// picker's zone. Handing the picker the raw instant showed the next day
    /// from UTC+12 on (noon UTC is 01:00 there), and an untouched save wrote
    /// that day back.
    static func pickerDay(forStoredOnset raw: String, calendar: Calendar = .current) -> Date? {
        CalendarDate.localDay(raw, calendar: calendar)
    }

    /// Whether a stored onset ISO instant and a locally-picked day represent the
    /// SAME calendar day — so the editor can skip re-emitting an untouched onset.
    /// The stored instant is read in UTC (matching how ``onsetInstant`` anchors it),
    /// the picked day in the local calendar.
    /// A bare `YYYY-MM-DD` (what a 1.50 server may echo) reads as written.
    static func isSameOnsetDay(storedInstant raw: String, asPickedDay day: Date, calendar: Calendar = .current) -> Bool {
        guard let storedDay = CalendarDate.components(raw) else { return false }
        let pickedDay = calendar.dateComponents([.year, .month, .day], from: day)
        return storedDay.year == pickedDay.year
            && storedDay.month == pickedDay.month
            && storedDay.day == pickedDay.day
    }

    /// Medium date (e.g. "Jun 10, 2026") from an ISO-8601 instant. Falls back to
    /// the raw string if unparseable. Routes through ``HLDateFormat`` so the field
    /// order honours the user's date-format preference.
    static func mediumDate(_ raw: String) -> String {
        if let date = ISO8601DateFormatter.fractional.date(from: raw) {
            return HLDateFormat.date(date, style: .abbreviated)
        }
        if let date = ISO8601DateFormatter.plain.date(from: raw) {
            return HLDateFormat.date(date, style: .abbreviated)
        }
        return raw
    }
}
