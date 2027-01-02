import Foundation

/// **bughunt #14 — a take records when it happened.**
///
/// A tap on a dose that is already past its slot sent the slot as `takenAt`
/// (`min(slot, now)`): the 08:00 dose taken at 14:30 read "08:00, on time"
/// in the history, on the web and in the doctor report, and the PK curve sat
/// six and a half hours early. The clamp was there because older servers
/// re-attributed a late `takenAt` by window band, tombstoned the slot row
/// and filed the dose as an extra one (RCA b197).
///
/// Server 1.49.0 binds a take on a named slot the same way on both intake
/// routes: an open row's own slot, or the `scheduledFor` a bulk entry names,
/// holds the dose behind the take however late (server `named-slot.ts`,
/// `existing-row-slot.ts`). 1.49.0 is also the version that first lists the
/// medication capabilities, so ``MedicationCapability/alreadyTaken`` being
/// listed says the server is at least that new. There the moment of the tap
/// goes out; on an older or unknown server the clamp stays.
///
/// A dose taken on time but logged late keeps its own way: the retro mark
/// in the history (`markIntakeRetroactively`) still sends the slot.
enum MedicationTakeInstant {
    /// Whether the server keeps a late take on the slot it names.
    static func serverKeepsLateTakeOnSlot(defaults: UserDefaults?) -> Bool {
        MedicationCapabilities.isOpen(.alreadyTaken, defaults: defaults)
    }

    /// `takenAt` for a take on `slot` tapped at `now`.
    static func takenAt(
        slot: Date,
        now: Date,
        defaults: UserDefaults? = MedicationCapabilities.appGroupDefaults
    ) -> Date {
        if serverKeepsLateTakeOnSlot(defaults: defaults) { return now }
        return min(slot, now)
    }
}
