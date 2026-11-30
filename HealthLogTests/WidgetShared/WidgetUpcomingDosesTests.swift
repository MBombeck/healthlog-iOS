import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **Bughunt 5, M11 — the next-dose widget knows more than one dose.**
///
/// A snapshot from 21:00 carried no next dose (the plan looks two hours
/// ahead), so the widget read "nothing due" through the 08:00 dose until iOS
/// granted the app a background run; and after a tap on one of two 08:00
/// doses it did not name the other.
@Suite("Bughunt 5 — next-dose widget upcoming slots (M11)")
struct WidgetUpcomingDosesTests {
    private func date(_ day: Int, _ hour: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
    }

    private func med(_ id: String, _ name: String, hour: Int) -> Medication {
        Medication(
            id: id,
            name: name,
            dose: "1",
            schedule: MedicationSchedule(times: [TimeOfDay(hour: hour, minute: 0)]),
            notificationsEnabled: true,
            active: true
        )
    }

    @Test("a 21:00 snapshot carries the 08:00 dose, and the 08:00 frame names it")
    func eveningSnapshotCarriesMorning() throws {
        let snapshot = WidgetSnapshot.make(medications: [med("m1", "Lisinopril", hour: 8)], derivedIntakes: [], now: date(24, 21))
        #expect(snapshot.nextDose == nil)
        let morning = try #require(snapshot.upcomingDoses.first)
        #expect(morning.medicationId == "m1")
        #expect(morning.scheduledAt == date(25, 8))
        #expect(snapshot.surfacedDose(at: date(24, 21)) == nil)
        #expect(snapshot.surfacedDose(at: date(25, 8)) == morning)
        #expect(snapshot.upcomingFrameDates(after: date(24, 21)).contains(date(25, 6)))
        #expect(snapshot.upcomingFrameDates(after: date(24, 21)).contains(date(25, 8)))
    }

    @Test("two doses at 08:00: after the tap on one, the widget names the other")
    func secondDoseAfterTap() throws {
        let snapshot = WidgetSnapshot.make(
            medications: [med("a", "A", hour: 8), med("b", "B", hour: 8)],
            derivedIntakes: [],
            now: date(25, 7)
        )
        let first = try #require(snapshot.nextDose)
        let other = try #require(snapshot.upcomingDoses.first { $0.scheduledAt == date(25, 8) })
        #expect(other.medicationId != first.medicationId)
        #expect(snapshot.surfacedDose(at: date(25, 7)) == first)
        #expect(snapshot.surfacedDose(at: date(25, 7), settled: { $0 == first }) == other)
    }

    @Test("a snapshot written before the field still decodes, with no upcoming slots")
    func legacySnapshotDecodes() throws {
        let current = WidgetSnapshot.make(medications: [med("m1", "X", hour: 8)], derivedIntakes: [], now: date(24, 21))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
        object.removeValue(forKey: "upcomingDoses")
        let legacy = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.upcomingDoses.isEmpty)
    }
}
