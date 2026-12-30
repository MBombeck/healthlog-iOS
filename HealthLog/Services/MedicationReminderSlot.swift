import Foundation

/// Which server slot a fired local reminder stands for.
///
/// Local reminders fire in the device zone; the server keeps every slot in the
/// account zone. At home both agree, and the delivery instant is the slot.
/// After a trip west the 08:00 reminder fires at 08:00 local, hours after the
/// account's 08:00 slot, and booking the delivery instant missed that slot by
/// more than the server's tolerance: the action created a stray row and left
/// the real slot open.
enum MedicationReminderSlot {
    // MARK: - D3 #6: one zone for the booking

    /// What a take from a local reminder or alarm sends: the slot it names and,
    /// on a device away from the account zone, the pin onto that slot.
    struct Booking: Equatable, Sendable {
        let scheduledFor: Date
        /// `forceSlotInstant`; `nil` at home, where the server's own
        /// attribution by `takenAt` already finds the slot.
        let pin: Date?
        /// What to send as `takenAt`: the moment of the take when pinned, the
        /// usual clamp otherwise.
        func takenAt(now: Date) -> Date {
            pin == nil ? min(scheduledFor, now) : now
        }
    }

    /// **One zone, the account's.** Local reminders and the critical alarms
    /// fire on the device's wall clock; the server keeps every slot in the
    /// account zone. Away from home the 08:00 reminder in Bangkok fires at
    /// 02:00 Berlin: booked by `takenAt` it matched no slot, was stored as an
    /// extra dose, and the account's 08:00 slot opened six hours later with a
    /// follow-up, a Live Activity saying "due", and the alarm path a second
    /// dose. West of home the alarm's take lay past the window and the slot
    /// was missed.
    ///
    /// The reminders stay on the device clock (the dose is taken when the
    /// phone rings, and AlarmKit's weekly alarms know no other zone); the
    /// booking is what moves: away from home it pins the take onto the
    /// account slot with the same day and wall-clock time, ahead or behind.
    /// The server checks that the pin is a real slot and refuses one another
    /// dose holds.
    ///
    /// `plannedSlot` is the slot the plan gave this reminder
    /// (``MedicationReminderClock/Dose``). It is booked as it is, also after a
    /// flight the plan knew nothing of; only a repeating trigger or alarm, or
    /// one an older build armed, comes without it.
    static func booking(
        deliveredAt: Date,
        plannedSlot: Date? = nil,
        deviceTimeZone: TimeZone = .current,
        accountTimeZone: TimeZone = ProfileTimeZoneBox.shared.current
    ) -> Booking {
        if let plannedSlot {
            let clock = MedicationReminderClock(account: accountTimeZone, device: deviceTimeZone)
            let away = clock.differs(at: deliveredAt)
                || abs(plannedSlot.timeIntervalSince(deliveredAt)) > MedicationReminderCompletion.driftTolerance
            return Booking(scheduledFor: plannedSlot, pin: away ? plannedSlot : nil)
        }
        guard let pin = foreignZonePin(
            deliveredAt: deliveredAt,
            deviceTimeZone: deviceTimeZone,
            accountTimeZone: accountTimeZone
        ) else {
            return Booking(scheduledFor: deliveredAt, pin: nil)
        }
        return Booking(scheduledFor: pin, pin: pin)
    }

    /// The account slot of a repeating reminder delivered away from home: the
    /// day and time the phone shows, on the account's clock, without the
    /// seconds a delivery may lag; `nil` when both clocks agree.
    static func foreignZonePin(
        deliveredAt: Date,
        deviceTimeZone: TimeZone,
        accountTimeZone: TimeZone
    ) -> Date? {
        let clock = MedicationReminderClock(account: accountTimeZone, device: deviceTimeZone)
        guard clock.differs(at: deliveredAt) else { return nil }
        let slot = clock.slot(ringing: deliveredAt)
        return Date(timeIntervalSince1970: (slot.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }
}
