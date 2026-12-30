import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore

    private typealias Measurement = HealthLogCore.Measurement
#else
    @testable import HealthLog

    private typealias Measurement = HealthLog.Measurement
#endif

/// #294: where a relayed reading came from, read by the rules of the
/// server's `reading-origin.ts`, and kept through every edit of the reading.
@Suite("Reading origin (#294)")
struct ReadingOriginTests {
    private func origin(_ source: MeasurementSource, _ version: String?, _ method: String? = nil) -> ReadingOrigin? {
        ReadingOrigin(source: source, sourceVersion: version, recordingMethod: method)
    }

    @Test("an Apple product type is its device family, a version number is none", arguments: [
        ("Watch7,1", "Apple Watch"), ("iPhone15,2", "iPhone"), ("iPad13,4", "iPad"),
        ("17.4", nil), ("Watch", nil), ("", nil)
    ] as [(String, String?)])
    func appleProductType(stored: String, device: String?) {
        #expect(origin(.appleHealth, stored)?.device == device)
        #expect(origin(.appleHealth, stored)?.app == nil)
    }

    @Test("Health Connect names app and device, either side alone as well")
    func healthConnect() {
        let both = origin(.healthConnect, "com.sec.android.app.shealth|Galaxy Watch6")
        #expect(both?.app == "Samsung Health")
        #expect(both?.device == "Galaxy Watch6")
        #expect(origin(.healthConnect, "com.strava|")?.app == "Strava")
        #expect(origin(.healthConnect, "com.strava|")?.device == nil)
        #expect(origin(.healthConnect, "|Pixel Watch 2")?.device == "Pixel Watch 2")
        #expect(origin(.healthConnect, "|") == nil)
        #expect(origin(.healthConnect, "no separator") == nil)
    }

    @Test("a package id is never shown, and no name is said twice")
    func quiet() {
        #expect(origin(.healthConnect, "org.example.app|") == nil)
        #expect(origin(.healthConnect, "org.example.app|Scale 3")?.app == nil)
        #expect(origin(.healthConnect, "com.google.android.apps.healthdata|") == nil)
        #expect(origin(.healthConnect, "com.withings.wiscale2|Withings Body+")?.app == nil)
        #expect(origin(.healthConnect, "com.withings.wiscale2|Withings Body+")?.device == "Withings Body+")
        #expect(origin(.manual, nil, "MANUAL") == nil)
    }

    @Test("an Apple Health row that names app and device reads like any other")
    func appleHealthWithApp() {
        let scale = origin(.appleHealth, "com.withings.wiScaleNG|Body+", "AUTOMATIC")
        #expect(scale?.app == "Withings")
        #expect(scale?.device == "Body+")
        #expect(scale?.method == .automatic)
        #expect(origin(.appleHealth, "com.apple.health|Apple Inc. Watch")?.device == "Apple Watch")
        #expect(origin(.appleHealth, "com.apple.health|Apple Inc. iPhone")?.app == nil)
    }

    @Test("only the two relays carry an origin; the way of recording holds for every source")
    func otherSources() {
        #expect(origin(.withings, "com.strava|Watch") == nil)
        #expect(origin(.external, nil, "MANUAL")?.method == .manual)
        #expect(origin(.healthConnect, nil, "SOMETHING_NEW") == nil)
    }

    // MARK: - From the wire into the reading

    private func wire(_ fields: String, type: String = "WEIGHT", id: String = "m1") throws -> MeasurementWireDTO {
        let json = #"""
        {"id":"\#(id)","type":"\#(type)","value":72.4,"measuredAt":"2026-12-03T06:10:00Z","source":"APPLE_HEALTH"\#(fields)}
        """#
        return try JSONDecoder.hlDefault.decode(MeasurementWireDTO.self, from: Data(json.utf8))
    }

    private static let watch = #","externalSourceVersion":"Watch7,1","recordingMethod":"AUTOMATIC","timeZone":"Asia/Kolkata""#

    @Test("both fields reach the reading; an older server, null and another type cost nothing")
    func decode() throws {
        let reading = try #require(try wire(Self.watch).toDomain())
        #expect(reading.origin?.device == "Apple Watch")
        #expect(reading.origin?.method == .automatic)
        #expect(try wire("").toDomain()?.origin == nil)
        #expect(try wire(#","externalSourceVersion":null,"recordingMethod":null"#).toDomain()?.origin == nil)
        #expect(try wire(#","externalSourceVersion":7,"recordingMethod":true"#).toDomain()?.origin == nil)
        // A server before 1.51.0 names the device alone.
        #expect(try wire(#","externalSourceVersion":"iPhone15,2""#).toDomain()?.origin?.method == nil)
    }

    @Test("a stored reading keeps its origin, one stored before this field still loads")
    func cache() throws {
        let reading = try #require(try wire(Self.watch).toDomain())
        let data = try JSONEncoder().encode(reading)
        #expect(try JSONDecoder().decode(Measurement.self, from: data) == reading)
        var old = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["origin"] = nil
        let loaded = try JSONDecoder().decode(Measurement.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(loaded.origin == nil)
        #expect(loaded.id == reading.id)
    }

    @Test("a blood pressure keeps what either half says")
    func bloodPressure() throws {
        let sys = try wire("", type: "BLOOD_PRESSURE_SYS", id: "s")
        let dia = try wire(Self.watch, type: "BLOOD_PRESSURE_DIA", id: "d")
        let merged = MeasurementAggregator.mergeBloodPressure([sys, dia])
        #expect(merged.count == 1)
        #expect(merged.first?.origin?.device == "Apple Watch")
        #expect(merged.first?.timeZone == "Asia/Kolkata")
        #expect(merged.first?.bloodPressureDiastolicId == "d")
    }

    @Test("a changed reading keeps every field the change does not name")
    func patchKeepsFields() throws {
        let reading = try #require(try wire(Self.watch + #","appleHealthMirror":true"#).toDomain())
        let changed = reading.applyingCreatePatch(MeasurementPatch(value: 71, measuredAt: nil, notes: "after breakfast"))
        #expect(changed.value == .scalar(71))
        #expect(changed.note == "after breakfast")
        #expect(changed.recordedAt == reading.recordedAt)
        #expect(changed.origin == reading.origin)
        #expect(changed.timeZone == "Asia/Kolkata")
        #expect(changed.appleHealthMirror == reading.appleHealthMirror)

        let saved = changed.completed(after: reading, glucoseContext: .fasting)
        #expect(saved == changed, "a weight takes no glucose context")
    }

    /// The names of the stored properties in which two readings differ. Read
    /// by reflection, so a field added later is held without a change here.
    private func changedFields(_ old: Measurement, _ new: Measurement) -> Set<String> {
        var changed: Set<String> = []
        for (before, after) in zip(Mirror(reflecting: old).children, Mirror(reflecting: new).children)
            where String(reflecting: before.value) != String(reflecting: after.value)
        {
            changed.insert(before.label ?? "")
        }
        return changed
    }

    @Test("every write changes only the fields it names, whatever else a reading carries")
    func writesKeepEveryOtherField() {
        var reading = Measurement(
            id: "local-1", kind: .glucose, recordedAt: .distantPast, value: .scalar(99), note: "before",
            source: .appleHealth, externalUUID: "hk-1", bloodPressureDiastolicId: "peer", glucoseContext: .fasting
        )
        reading.sleepSplit = SleepNightSplit(mainAsleepMinutes: 400, napCount: 1, napAsleepMinutes: 30)
        reading.appleHealthMirror = true
        reading.timeZone = "Asia/Kolkata"
        reading.origin = origin(.appleHealth, "Watch7,1", "AUTOMATIC")
        for field in Mirror(reflecting: reading).children {
            #expect(String(reflecting: field.value) != "nil", "\(field.label ?? "") is empty, so nothing below holds it")
        }

        #expect(changedFields(reading, reading.refreshed(idFromServer: "srv-1")) == ["id"])
        #expect(changedFields(reading, reading.refreshed(idFromServer: "srv-1", diastolicIdFromServer: "srv-2"))
            == ["id", "bloodPressureDiastolicId"])
        #expect(changedFields(reading, reading.applyingCreatePatch(MeasurementPatch(value: 110, notes: "after"))) == ["value", "note"])
        #expect(changedFields(reading, reading.applyingCreatePatch(MeasurementPatch())).isEmpty)
        #expect(changedFields(reading, reading.completed(after: reading, glucoseContext: .bedtime)) == ["glucoseContext"])
    }

    @Test("the answer to an edit keeps the diastolic half when the server leaves it out")
    func answerKeepsPeer() throws {
        let sys = try wire(Self.watch, type: "BLOOD_PRESSURE_SYS", id: "s")
        let dia = try wire("", type: "BLOOD_PRESSURE_DIA", id: "d")
        let edited = MeasurementWireDTO.pairedBloodPressure(systolic: sys, diastolic: dia)
        let answer = try #require(sys.toDomain())
        let saved = answer.completed(after: edited, glucoseContext: nil)
        #expect(saved.bloodPressureDiastolicId == "d")
        #expect(saved.origin?.device == "Apple Watch")
    }
}
