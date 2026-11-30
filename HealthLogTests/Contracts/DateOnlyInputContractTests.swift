import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Server 1.50.0 (#203, server PR #1687, feature key
/// `records.date-only-input`): date-only inputs take a plain `YYYY-MM-DD`, and
/// "not in the future" is judged per calendar day in the profile's zone. With
/// the key every write path of a picked day sends the key, unclamped; without
/// it the bodies stay as they were. The date of birth sent its key before and
/// a 1.49 server takes it (`dateOfBirthForStorage`), so it needs no key, and a
/// refused one now names its reason under the field.
@MainActor
@Suite("Date-only input (records.date-only-input)")
struct DateOnlyInputContractTests {
    static let auckland: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        return calendar
    }()

    static let newYork: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    /// 30 November 2026, 09:00 in Auckland (UTC+13): still 29 November in UTC,
    /// and noon UTC of the 30th lies 16 hours ahead.
    static let aucklandMorning = ISO8601DateFormatter.plain.date(from: "2026-11-29T20:00:00Z")!

    static func json(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func isolatedDefaults() -> UserDefaults {
        let name = "date-only-input-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: - Key

    @Test("The key is read from the remembered /api/version features")
    func keyIsRemembered() {
        #expect(ServerFeatureKey.recordsDateOnlyInput.rawValue == "records.date-only-input")
        let defaults = Self.isolatedDefaults()
        #expect(!DateOnlyInput.isOpen(defaults: defaults), "never probed is closed")
        ServerFeatureKeys.record(["daily.morning"], defaults: defaults)
        #expect(!DateOnlyInput.isOpen(defaults: defaults))
        ServerFeatureKeys.record(["records.date-only-input"], defaults: defaults)
        #expect(DateOnlyInput.isOpen(defaults: defaults))
    }

    // MARK: - Allergy onsetAt

    @Test("Allergy create: today in Auckland before noon UTC goes as the day with the key, unclamped")
    func allergyCreateWithKey() throws {
        let onset = RecordsDateFormat.onsetWireValue(
            forDay: Self.aucklandMorning, dateOnly: true, calendar: Self.auckland, now: Self.aucklandMorning
        )
        let body = try Self.json(AllergyCreate(substance: "Birke", onsetAt: onset))
        #expect(body["onsetAt"] as? String == "2026-11-30")
    }

    @Test("Allergy create without the key: the noon anchor, clamped to now, as before")
    func allergyCreateWithoutKey() throws {
        let onset = RecordsDateFormat.onsetWireValue(
            forDay: Self.aucklandMorning, dateOnly: false, calendar: Self.auckland, now: Self.aucklandMorning
        )
        let body = try Self.json(AllergyCreate(substance: "Birke", onsetAt: onset))
        #expect(body["onsetAt"] as? String == "2026-11-29T20:00:00Z")
        let earlier = try #require(Self.auckland.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 9)))
        #expect(
            RecordsDateFormat.onsetWireValue(forDay: earlier, dateOnly: false, calendar: Self.auckland, now: Self.aucklandMorning)
                == "2026-11-20T12:00:00Z"
        )
    }

    @Test("Allergy patch: the day with the key, the instant without")
    func allergyPatch() throws {
        let day = try #require(Self.auckland.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 9)))
        let withKey = RecordsDateFormat.onsetWireValue(forDay: day, dateOnly: true, calendar: Self.auckland, now: Self.aucklandMorning)
        let withoutKey = RecordsDateFormat.onsetWireValue(forDay: day, dateOnly: false, calendar: Self.auckland, now: Self.aucklandMorning)
        #expect(try Self.json(AllergyPatch(onsetAt: .set(withKey)))["onsetAt"] as? String == "2026-11-20")
        #expect(try Self.json(AllergyPatch(onsetAt: .set(withoutKey)))["onsetAt"] as? String == "2026-11-20T12:00:00Z")
    }

    @Test("An untouched onset is recognised whether the server echoes an instant or a bare day")
    func untouchedOnset() throws {
        let day = try #require(Self.auckland.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12)))
        #expect(RecordsDateFormat.isSameOnsetDay(storedInstant: "2026-11-20T12:00:00.000Z", asPickedDay: day, calendar: Self.auckland))
        #expect(RecordsDateFormat.isSameOnsetDay(storedInstant: "2026-11-20", asPickedDay: day, calendar: Self.auckland))
        #expect(!RecordsDateFormat.isSameOnsetDay(storedInstant: "2026-11-21", asPickedDay: day, calendar: Self.auckland))
    }

    @Test("The onset picker offers today")
    func onsetRangeOffersToday() {
        let range = RecordsDateFormat.onsetRange
        #expect(range.contains(Date.now.addingTimeInterval(-1)))
    }

    // MARK: - Lab takenAt (scanned report: POST /api/labs and the OCR commit rows)

    @Test("Lab scan: the sample day goes as the day with the key, the instant without")
    func labScanBodies() throws {
        let row = LabScanRow(server: LabsOCRRow(analyte: "Ferritin", value: 80, unit: "ng/ml"), biomarkerId: nil)
        let withKey = LabScanStore.takenAtWire(Self.aucklandMorning, dateOnly: true, calendar: Self.auckland)
        let withoutKey = LabScanStore.takenAtWire(Self.aucklandMorning, dateOnly: false, calendar: Self.auckland)
        #expect(withKey == "2026-11-30")
        #expect(withoutKey == "2026-11-29T20:00:00Z")
        #expect(try Self.json(LabScanStore.body(for: row, takenAt: withKey))["takenAt"] as? String == "2026-11-30")
        #expect(try Self.json(LabScanStore.body(for: row, takenAt: withoutKey))["takenAt"] as? String == "2026-11-29T20:00:00Z")
        let commitWithKey = try Self.json(LabScanStore.commitChunks([row], takenAt: withKey)[0].body)
        let rows = try #require(commitWithKey["rows"] as? [[String: Any]])
        #expect(rows.first?["takenAt"] as? String == "2026-11-30")
        let commitWithout = try Self.json(LabScanStore.commitChunks([row], takenAt: withoutKey)[0].body)
        #expect((commitWithout["rows"] as? [[String: Any]])?.first?["takenAt"] as? String == "2026-11-29T20:00:00Z")
    }

    @Test("A report day read by the server keeps its day west of UTC, and today's is not refused")
    func reportDateKeepsTheDay() throws {
        let now = try #require(ISO8601DateFormatter.plain.date(from: "2026-11-29T14:00:00Z")) // 09:00 New York
        let picked = try #require(LabScanStore.reportDate("2026-11-28", notAfter: now, calendar: Self.newYork))
        #expect(LabScanStore.takenAtWire(picked, dateOnly: true, calendar: Self.newYork) == "2026-11-28")
        #expect(Self.newYork.component(.day, from: picked) == 28, "the picker shows the report's day")
        let anchored = try #require(LabScanStore.reportDate("2026-11-28T00:00:00Z", notAfter: now, calendar: Self.newYork))
        #expect(Self.newYork.component(.day, from: anchored) == 28)
        let today = try #require(LabScanStore.reportDate(
            "2026-11-30", notAfter: Self.aucklandMorning, calendar: Self.auckland
        ))
        #expect(today <= Self.aucklandMorning)
        #expect(LabScanStore.takenAtWire(today, dateOnly: true, calendar: Self.auckland) == "2026-11-30")
        #expect(LabScanStore.reportDate("2026-12-01", notAfter: Self.aucklandMorning, calendar: Self.auckland) == nil)
    }

    // MARK: - dateOfBirth

    @Test("The date of birth goes as its day with and without the key (a 1.49 server takes the key)")
    func dateOfBirthBody() throws {
        let picked = try #require(Self.auckland.date(from: DateComponents(year: 1984, month: 3, day: 7, hour: 0)))
        var patch = ProfilePatch()
        patch.dateOfBirth = .some(picked)
        let encoder = JSONEncoder()
        let data = try encoder.encode(patch)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        // The patch keys the day in the device calendar; the picker runs there.
        #expect(body["dateOfBirth"] as? String == CalendarDate.key(forPicked: picked))
    }

    @Test("A refused date of birth names its reason under the field, in a partial 200 and in a 422")
    func dateOfBirthRefusal() throws {
        let json = #"""
        {"data":{"username":"anna",
          "rejectedFields":[{"path":"dateOfBirth","code":"custom","message":"Date must not be in the future"}]},"error":null}
        """#
        let envelope = try JSONDecoder.hlDefault.decode(APIEnvelope<ProfilePatchResult>.self, from: Data(json.utf8))
        let result = try #require(envelope.data)
        let field = try #require(result.rejectedFields.first)
        #expect(result.isPartial)
        #expect(field.reasonText == String(localized: "profile.rejected.reason.dateOfBirth"))
        #expect(field.fieldLabel == String(localized: "Date of birth"))
        #expect(EditProfileScreen.showsRejectionAtField("dateOfBirth"), "under the picker, not in the summary")
        #expect(!EditProfileScreen.showsRejectionAtField("heightCm"))

        let refusal = #"""
        {"data":null,"error":"Nothing was saved. Fix the \"dateOfBirth\" field and try again.",
         "details":{"issues":[{"path":"dateOfBirth","code":"custom","message":"Invalid date"}]},
         "meta":{"errorCode":"profile.update.nothingSaved"}}
        """#
        let typed = try #require(ProfileWriteRefusal.from(path: "/api/user/profile", status: 422, body: Data(refusal.utf8)))
        #expect(typed.fields.map(\.path) == ["dateOfBirth"])
        #expect(typed.fields.first?.reasonText == String(localized: "profile.rejected.reason.dateOfBirth"))
    }
}
