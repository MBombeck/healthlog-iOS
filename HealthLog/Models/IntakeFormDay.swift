import Foundation

/// **What the intake form knows about the chosen time**, and what follows for
/// a take, for a skip and for the save.
///
/// Opened freely, a skip reaches as far ahead as a take: six hours. At 10:20
/// "Skipped" does not mean the dose of 21:15. Opened from a certain dose (the
/// card, the medication's page), that dose is the one skipped, however far
/// ahead. Another day or another medication lets go of it.
///
/// The form never turns the person's choice into the other one. With nothing to
/// skip it says so, and nothing can be saved.
public struct IntakeFormDay: Equatable, Sendable {
    /// The dose the form was opened from.
    public struct Named: Equatable, Sendable {
        public let medicationID: String
        public let instant: Date
        public let openedAt: Date

        public init(medicationID: String, instant: Date, openedAt: Date) {
            self.medicationID = medicationID
            self.instant = instant
            self.openedAt = openedAt
        }
    }

    public let medicationID: String
    public let takenAt: Date
    /// The day as it was read, with the hours beside it.
    public let read: IntakeSlotAttribution.DayRead
    public let calendar: Calendar
    public var named: Named?

    public init(
        medicationID: String, takenAt: Date, read: IntakeSlotAttribution.DayRead, calendar: Calendar, named: Named? = nil
    ) {
        self.medicationID = medicationID
        self.takenAt = takenAt
        self.read = read
        self.calendar = calendar
        self.named = named
    }

    /// The dose the form still stands on.
    private var opened: Named? {
        named.flatMap {
            $0.medicationID == medicationID && calendar.isDate($0.openedAt, inSameDayAs: takenAt) ? $0 : nil
        }
    }

    /// Whether the day was read and no longer has `instant` open: taken or
    /// skipped elsewhere. The day after next was not read and says nothing.
    private func isSettled(_ instant: Date) -> Bool {
        guard let slots = read.slots, let window = IntakeSlotAttribution.window(for: takenAt, calendar: calendar),
              window.contains(instant) else { return false }
        return !slots.contains { abs($0.instant.timeIntervalSince(instant)) < 60 }
    }

    /// Whether "Skipped" stands to choose: a dose of the day is open, or the
    /// form was opened from one.
    public var offersSkip: Bool {
        opened != nil || !(read.inReach(of: takenAt, calendar: calendar).slots ?? []).isEmpty
    }

    public func attribution(skipped: Bool, countNear: Bool) -> IntakeSlotAttribution {
        if skipped, let opened {
            guard !isSettled(opened.instant) else { return .noSlot }
            let clock = calendar.dateComponents([.hour, .minute], from: opened.instant)
            return .skip(.init(
                time: TimeOfDay(hour: clock.hour ?? 0, minute: clock.minute ?? 0), instant: opened.instant,
                gapMinutes: abs(opened.instant.timeIntervalSince(takenAt)) / 60
            ))
        }
        return IntakeSlotAttribution.resolve(
            takenAt: takenAt, day: read.inReach(of: takenAt, calendar: calendar), skipped: skipped, countNear: countNear
        )
    }

    /// Whether the form may save: the day is read or known to be unreadable,
    /// and a skip names the dose it skips.
    public func canSave(skipped: Bool) -> Bool {
        read != .loading && attribution(skipped: skipped, countNear: true) != .noSlot
    }
}
