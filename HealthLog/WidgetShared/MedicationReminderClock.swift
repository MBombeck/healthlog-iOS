import Foundation

/// **A planned dose has two instants: the slot it belongs to and the moment it
/// rings.**
///
/// The server keeps every slot on the account's clock. Reminders and alarms
/// ring on the phone's clock: the 08:00 dose rings at 08:00 where the person
/// is. At home both are one instant. Away they are hours apart, and code that
/// held only one of them had to guess the other: a dose planned at the
/// server's next due date rang at 02:00 in New York, the tap read 02:00 as the
/// dose's wall-clock time and named a slot no plan has, and the server refused
/// the take.
///
/// This is the one translation. A plan reads its slots on the account's clock,
/// asks here when each rings, and carries both (``Dose``). Only what cannot
/// carry the slot, a trigger or alarm that repeats, asks for it again when it
/// rings (``slot(ringing:)``).
public struct MedicationReminderClock: Equatable, Sendable {
    public let account: TimeZone
    public let device: TimeZone
    /// The phone's last changes of zone, oldest first. Without them a flight
    /// east swallows a dose: its time where the phone landed has passed before
    /// the phone arrived, and its time at home is still to come.
    public let travels: [Travel]

    public init(account: TimeZone, device: TimeZone, travels: [Travel] = []) {
        self.account = account
        self.device = device
        self.travels = travels
    }

    /// The moment this phone's reminders were first planned in another zone.
    public struct Travel: Codable, Equatable, Sendable {
        public let at: Date
        /// The zone they were planned in until then.
        public let from: TimeZone

        public init(at: Date, from: TimeZone) {
            self.at = at
            self.from = from
        }
    }

    /// Both clocks in one zone.
    public init(home zone: TimeZone) {
        self.init(account: zone, device: zone)
    }

    /// One planned dose.
    public struct Dose: Hashable, Sendable {
        /// The server's slot, what a take or skip of this dose names.
        public let slot: Date
        /// When the phone rings for it.
        public let rings: Date

        public init(slot: Date, rings: Date) {
            self.slot = slot
            self.rings = rings
        }
    }

    /// When the dose of `slot` rings: the slot's wall-clock time on the
    /// device's clock. If that moment had already passed when the phone
    /// arrived in this zone, it never rang here; the dose keeps the moment it
    /// had before the trip, which has rung already or is still to come.
    public func rings(for slot: Date) -> Date {
        var rings = Self.sameWallClock(slot, from: account, to: travels.first?.from ?? device)
        for (index, travel) in travels.enumerated() {
            let zone = index + 1 < travels.count ? travels[index + 1].from : device
            let there = Self.sameWallClock(slot, from: account, to: zone)
            if there > travel.at { rings = there }
        }
        return rings
    }

    /// The account's instant with the wall-clock time the device shows at
    /// `ring`: the slot of a reminder that rang then.
    public func slot(ringing ring: Date) -> Date {
        Self.sameWallClock(ring, from: device, to: account)
    }

    /// Whether the two clocks show another time at `instant`.
    public func differs(at instant: Date) -> Bool {
        account.secondsFromGMT(for: instant) != device.secondsFromGMT(for: instant)
    }

    private static func sameWallClock(_ instant: Date, from: TimeZone, to: TimeZone) -> Date {
        guard from.secondsFromGMT(for: instant) != to.secondsFromGMT(for: instant) else { return instant }
        var source = Calendar(identifier: .gregorian)
        source.timeZone = from
        var target = Calendar(identifier: .gregorian)
        target.timeZone = to
        let clock = source.dateComponents([.year, .month, .day, .hour, .minute, .second], from: instant)
        return target.date(from: clock) ?? instant
    }
}
