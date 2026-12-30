import Foundation
@testable import HealthLog
import Testing

/// The emergency plan and the rescue medication of a seizure type in the
/// app's editor (#284): what a save sends, and which medications the
/// picker offers.
@Suite("Seizure rescue plan (#284)")
struct SeizureRescuePlanTests {
    private static let stored = SeizureTypeDTO(
        id: "type-1",
        label: "Der Große",
        ilaeType: .focalImpaired,
        rescuePlan: "Nach drei Minuten Buccolam geben.",
        rescueMedicationId: "med-1",
        rescueMedicationName: "Buccolam",
        rescueDoseAmount: 7.125,
        rescueDoseUnit: "mg",
        rescueRoute: .buccal
    )

    private static func medication(_ id: String, asNeeded: Bool, tracks: Bool = true, dose: String = "10 mg") throws -> Medication {
        let json = """
        {"id":"\(id)","name":"Mittel \(id)","dose":"\(dose)","active":true,"notificationsEnabled":false,\
        "schedules":[],"asNeeded":\(asNeeded),"trackIntake":\(tracks)}
        """
        return try JSONDecoder().decode(MedicationWireDTO.self, from: Data(json.utf8)).toDomain()
    }

    private func body(_ draft: SeizureRescuePlanDraft, from type: SeizureTypeDTO?) throws -> [String: Any] {
        var write = SeizureTypeWrite()
        draft.apply(to: &write, from: type)
        let data = try JSONEncoder().encode(write)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("An untouched plan is not sent, whatever digits the dose has")
    func untouched() throws {
        #expect(try body(SeizureRescuePlanDraft(Self.stored), from: Self.stored).isEmpty)
        #expect(try body(SeizureRescuePlanDraft(nil), from: nil).isEmpty)
    }

    @Test("A new type sends every field that was filled in")
    func newType() throws {
        var draft = SeizureRescuePlanDraft(nil)
        draft.plan = " Notruf nach fünf Minuten. "
        draft.medicationId = "med-2"
        draft.amount = "10"
        draft.unit = " mg "
        draft.route = .intranasal
        let sent = try body(draft, from: nil)
        #expect(sent["rescuePlan"] as? String == "Notruf nach fünf Minuten.")
        #expect(sent["rescueMedicationId"] as? String == "med-2")
        #expect(sent["rescueDoseAmount"] as? Double == 10)
        #expect(sent["rescueDoseUnit"] as? String == "mg")
        #expect(sent["rescueRoute"] as? String == "INTRANASAL")
    }

    @Test("Only the changed field travels; an emptied one as null")
    func changedOnly() throws {
        var draft = SeizureRescuePlanDraft(Self.stored)
        draft.plan = ""
        draft.route = nil
        let sent = try body(draft, from: Self.stored)
        #expect(Set(sent.keys) == ["rescuePlan", "rescueRoute"])
        #expect(sent["rescuePlan"] is NSNull)
        #expect(sent["rescueRoute"] is NSNull)
    }

    @Test("Taking the medication out clears its dose, unit and route with it")
    func medicationRemoved() throws {
        var draft = SeizureRescuePlanDraft(Self.stored)
        draft.medicationId = nil
        draft.amount = "keine Zahl"
        #expect(draft.isValid, "a hidden dose does not hold the save back")
        let sent = try body(draft, from: Self.stored)
        #expect(Set(sent.keys) == ["rescueMedicationId", "rescueDoseAmount", "rescueDoseUnit", "rescueRoute"])
        #expect(sent.values.allSatisfy { $0 is NSNull })
    }

    @Test("A dose without a visible medication stays as it is")
    func medicationNotVisible() throws {
        // A delegate without the medications section reads no medication.
        let hidden = SeizureTypeDTO(id: "type-2", label: "x", ilaeType: .focalImpaired, rescueDoseAmount: 5, rescueDoseUnit: "mg")
        #expect(try body(SeizureRescuePlanDraft(hidden), from: hidden).isEmpty)
    }

    @Test("The amount is a positive number up to the server's bound, or empty", arguments: [
        ("", true), ("5", true), ("0", false), ("-1", false), ("abc", false), ("100001", false)
    ])
    func amount(text: String, valid: Bool) {
        var draft = SeizureRescuePlanDraft(Self.stored)
        draft.amount = text
        #expect(draft.isValid == valid)
    }

    @Test("The picker offers tracked as-needed medications, and the stored one")
    func options() throws {
        let list = try [
            Self.medication("a", asNeeded: true),
            Self.medication("b", asNeeded: false),
            Self.medication("c", asNeeded: true, tracks: false),
            Self.medication("d", asNeeded: true, dose: "")
        ]
        #expect(SeizureRescuePlanDraft.options(list, editing: nil).map(\.title) == ["Mittel a (10 mg)", "Mittel d"])
        let withStored = SeizureRescuePlanDraft.options(list, editing: Self.stored)
        #expect(withStored.map(\.id) == ["a", "d", "med-1"])
        #expect(withStored.last?.title == "Buccolam")
    }
}
