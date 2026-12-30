import Foundation

/// What makes two lab values the same reading: one analyte on one day. The
/// scan review and the document review ask it alike, so a report that was
/// scanned once and stored as a document later is recognised on both ways.
struct LabReadingKey: Equatable {
    /// The marker the value goes to; `nil` while only its name is known.
    let markerId: String?
    /// The name, folded (``LabScanStore/normalize(_:)``).
    let name: String
    /// `YYYY-MM-DD`.
    let day: String

    init(markerId: String?, name: String, day: String) {
        self.markerId = markerId
        self.name = LabScanStore.normalize(name)
        self.day = day
    }

    /// A stored value, on the day the labs surface shows it at.
    init?(_ reading: LabResultDTO, calendar: Calendar = .current) {
        guard let date = LabsDateFormat.readingDate(reading.takenAt, calendar: calendar)
            ?? CalendarDate.localDay(reading.takenAt, calendar: calendar) else { return nil }
        self.init(
            markerId: reading.biomarkerId,
            name: reading.analyte,
            day: CalendarDate.key(forPicked: date, calendar: calendar)
        )
    }

    /// Two markers are told apart by their ids, whatever they are called
    /// ("Glucose" in blood and in urine). The name decides only where one side
    /// has no marker.
    func isSameReading(as other: LabReadingKey) -> Bool {
        guard day == other.day else { return false }
        if let markerId, let theirs = other.markerId { return markerId == theirs }
        return !name.isEmpty && name == other.name
    }
}
