import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **Bughunt 5, H1 and M5 — what the medication editor sends.**
///
/// H1: the course row carried a "one-time dose" switch beside the cadence
/// picker's "One-time dose" choice, and only the picker reached the wire. The
/// picker is now the one handle: it seeds and releases the course window, and
/// the draft reads `isOneShot` from it.
///
/// M5: "No end date" and an emptied pack size were a `nil` the synthesized
/// encoder omits, so the server kept the old value. They are now an explicit
/// `null`, and the pack size takes the server's full `1...1000`.
@Suite("Bughunt 5 — medication editor H1 and M5")
struct MedicationEditorScreensATests {
    static func json(endsOn: String? = nil, dosesPerUnit: Int? = nil, oneShot: Bool = false) -> String {
        let ends = endsOn.map { "\"\($0)\"" } ?? "null"
        let starts = endsOn != nil || oneShot ? "\"2026-11-01\"" : "null"
        let doses = dosesPerUnit.map(String.init) ?? "null"
        return """
        {"id":"med-1","name":"Naproxen","dose":"400 mg","treatmentClass":"GENERIC","dosesPerUnit":\(doses),\
        "unitsPerDose":1,"active":true,"notificationsEnabled":true,"liveActivityEnabled":false,\
        "criticalAlarmEnabled":false,"pausedAt":null,"snoozedUntil":null,"nextDueAt":null,"nextDueOverdue":false,\
        "startsOn":\(starts),"endsOn":\(oneShot ? starts : ends),"oneShot":\(oneShot),"asNeeded":false,\
        "trackIntake":true,"courseStatus":"CURRENT","intakeActionable":true,"createdAt":"2026-09-01T08:00:00.000Z",\
        "schedules":[\(MedicationTrackIntakeV1391Tests.schedule("08:00"))],"category":"OTHER",\
        "externalSource":null,"lastTakenAt":null,"todayEventCount":0,"stockDosesRemaining":null,"runwayDays":null}
        """
    }

    static func medication(endsOn: String? = nil, dosesPerUnit: Int? = nil, oneShot: Bool = false) throws -> Medication {
        try JSONDecoder.hlDefault.decode(
            MedicationWireDTO.self,
            from: Data(json(endsOn: endsOn, dosesPerUnit: dosesPerUnit, oneShot: oneShot).utf8)
        ).toDomain()
    }

    static func body(_ patch: MedicationsRepository.MedicationPatch) throws -> [String: Any] {
        let data = try JSONEncoder.hlDefault.encode(patch)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static let day = Date(timeIntervalSince1970: 1_795_000_000)

    // MARK: - H1

    @Test("H1: choosing One-time dose seeds the start with today and pins the end to it")
    func oneShotSeedsStart() {
        let window = MedicationCadenceLogic.courseWindow(
            switchingFrom: .daily, to: .oneShot, startsOn: nil, endsOn: nil, today: Self.day
        )
        #expect(window.startsOn == Self.day)
        #expect(window.endsOn == Self.day)
        // With that window the one-time cadence can be saved.
        #expect(MedicationCadenceLogic.isCadenceValid(
            value: MedicationCadenceLogic.encode(.oneShot, .makeDefault()),
            times: [TimeOfDay(hour: 8, minute: 0)],
            startsOn: window.startsOn, endsOn: window.endsOn, graceMinutes: nil
        ))
    }

    @Test("H1: leaving One-time dose releases the pinned end, other switches keep the window")
    func leavingOneShotReleasesEnd() {
        let out = MedicationCadenceLogic.courseWindow(
            switchingFrom: .oneShot, to: .daily, startsOn: Self.day, endsOn: Self.day, today: Self.day
        )
        #expect(out.startsOn == Self.day)
        #expect(out.endsOn == nil)
        let end = Self.day.addingTimeInterval(86400 * 7)
        let kept = MedicationCadenceLogic.courseWindow(
            switchingFrom: .daily, to: .weekdays, startsOn: Self.day, endsOn: end, today: Self.day
        )
        #expect(kept.startsOn == Self.day)
        #expect(kept.endsOn == end)
    }

    @Test("H1: the draft's one-time flag is the cadence; the PUT follows it both ways")
    func draftOneShotFollowsCadence() throws {
        let daily = try Self.medication()
        var draft = MedicationEditDraft(prefill: EditMedicationFormState(from: daily))
        draft.cadenceKind = .oneShot
        draft.startsOn = Self.day
        draft.endsOn = Self.day
        #expect(draft.isOneShot)
        #expect(draft.patch(for: daily).oneShot == true)

        let once = try Self.medication(oneShot: true)
        var back = MedicationEditDraft(prefill: EditMedicationFormState(from: once))
        #expect(back.isOneShot)
        back.cadenceKind = .daily
        #expect(!back.isOneShot)
        #expect(back.patch(for: once).oneShot == false)
    }

    // MARK: - M5

    @Test("M5: No end date on a medication with an end sends endsOn null")
    func noEndDateSendsNull() throws {
        let med = try Self.medication(endsOn: "2026-12-31")
        var draft = MedicationEditDraft(prefill: EditMedicationFormState(from: med))
        #expect(draft.endsOn != nil)
        draft.endsOn = nil
        let body = try Self.body(draft.patch(for: med))
        #expect(body.keys.contains("endsOn"))
        #expect(body["endsOn"] is NSNull)
    }

    @Test("M5: an untouched edit names neither endsOn nor a null pack size")
    func untouchedKeepsKeysOut() throws {
        let med = try Self.medication(endsOn: "2026-12-31", dosesPerUnit: 28)
        let draft = MedicationEditDraft(prefill: EditMedicationFormState(from: med))
        let body = try Self.body(draft.patch(for: med))
        #expect(!body.keys.contains("endsOn"))
        #expect(body["dosesPerUnit"] as? Int == 28)
    }

    @Test("M5: emptying the pack size sends dosesPerUnit null")
    func emptiedPackSizeSendsNull() throws {
        let med = try Self.medication(dosesPerUnit: 28)
        var draft = MedicationEditDraft(prefill: EditMedicationFormState(from: med))
        draft.dosesPerUnitText = ""
        let body = try Self.body(draft.patch(for: med))
        #expect(body.keys.contains("dosesPerUnit"))
        #expect(body["dosesPerUnit"] is NSNull)
    }

    @Test("M5: the pack size takes the server's 1 to 1000, anything else blocks Save")
    func packSizeRange() {
        #expect(MedicationFormLogic.parseDosesPerUnit("500") == 500)
        #expect(MedicationFormLogic.parseDosesPerUnit("1000") == 1000)
        #expect(MedicationFormLogic.parseDosesPerUnit("1001") == nil)
        #expect(MedicationFormLogic.isDosesPerUnitTextValid(""))
        #expect(MedicationFormLogic.isDosesPerUnitTextValid("1000"))
        #expect(!MedicationFormLogic.isDosesPerUnitTextValid("1001"))
        #expect(!MedicationFormLogic.isDosesPerUnitTextValid("0"))
        #expect(!MedicationFormLogic.isDosesPerUnitTextValid("abc"))
    }

    @Test("M5: a queued clear survives the outbox round trip; an old payload stays a no-op")
    func outboxRoundTrip() throws {
        var patch = MedicationsRepository.MedicationPatch(name: "X")
        patch.clearsEndsOn = true
        patch.clearsDosesPerUnit = true
        let data = try JSONEncoder.hlDefault.encode(patch)
        let decoded = try JSONDecoder.hlDefault.decode(MedicationsRepository.MedicationPatch.self, from: data)
        #expect(decoded.clearsEndsOn)
        #expect(decoded.clearsDosesPerUnit)
        #expect(decoded.name == "X")

        let legacy = #"{"name":"X","endsOn":"2026-12-31","autoMarkTaken":true,"note":"n"}"#
        let old = try JSONDecoder.hlDefault.decode(MedicationsRepository.MedicationPatch.self, from: Data(legacy.utf8))
        #expect(!old.clearsEndsOn)
        #expect(!old.clearsDosesPerUnit)
        #expect(old.endsOn == "2026-12-31")
        #expect(old.autoMarkTaken == true)
        #expect(old.note == "n")
    }
}

/// **Bughunt 5, M3 — supply writes no longer fail in silence.**
@Suite("Bughunt 5 — supply editor M3")
@MainActor
struct MedicationSupplyEditorScreensATests {
    @Test("M3: a 422 or 403 comes back to the sheet; a queued write does not")
    func refusalReachesTheSheet() async {
        let refused = await MedicationSupplyEditorSheet.writeOutcome {
            throw HLError.server(status: 422, code: "validation", message: "nope")
        }
        #expect(refused == .server(status: 422, code: "validation", message: "nope"))
        let managed = await MedicationSupplyEditorSheet.writeOutcome {
            throw HLError.server(status: 403, code: nil, message: "managed")
        }
        #expect(managed != nil)
        let queued = await MedicationSupplyEditorSheet.writeOutcome { throw HLError.offline }
        #expect(queued == nil)
        let landed = await MedicationSupplyEditorSheet.writeOutcome {}
        #expect(landed == nil)
    }

    @Test("M3: a correction that only moves the expiry does not resend the remaining count")
    func expiryOnlyCorrection() throws {
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        let later = opened.addingTimeInterval(86400 * 30)
        let patch = try #require(MedicationSupplyEditorSheet.correctionPatch(
            units: 20, initialUnits: 20,
            hasExpiry: true, expiry: later, initialHasExpiry: true, initialExpiry: opened
        ))
        #expect(patch.unitsRemaining == nil)
        #expect(patch.printedExpiry == .set(later))

        let count = try #require(MedicationSupplyEditorSheet.correctionPatch(
            units: 12, initialUnits: 20,
            hasExpiry: true, expiry: opened, initialHasExpiry: true, initialExpiry: opened
        ))
        #expect(count.unitsRemaining == 12)
        #expect(count.printedExpiry == .unchanged)

        let cleared = try #require(MedicationSupplyEditorSheet.correctionPatch(
            units: 20, initialUnits: 20,
            hasExpiry: false, expiry: opened, initialHasExpiry: true, initialExpiry: opened
        ))
        #expect(cleared.printedExpiry == .clear)

        #expect(MedicationSupplyEditorSheet.correctionPatch(
            units: 20, initialUnits: 20,
            hasExpiry: true, expiry: opened, initialHasExpiry: true, initialExpiry: opened
        ) == nil)
    }
}
