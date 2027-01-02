import Foundation
@testable import HealthLog
import Testing

/// Server 1.51 (#227, HealthLog PR #1982): `summaries` carries only the
/// types with a reading. A 1.50 server sent an empty summary for every type.
/// Each reader of the map takes a missing key as `count` 0, so both shapes
/// must show the same thing.
@Suite("1.51 summaries — only types with a reading")
struct SummariesWithReadingsOnlyTests {
    /// The types with a reading, as both servers send them.
    private static let readings: [String: String] = [
        "WEIGHT": #"{"count":30,"latest":72.4,"min":71.8,"max":73.1,"mean":72.5,"avg7":72.3,"avg30":72.5}"#,
        "BLOOD_PRESSURE_SYS": #"{"count":30,"latest":126,"min":118,"max":134,"mean":125,"avg7":124,"avg30":125}"#,
        "BLOOD_PRESSURE_DIA": #"{"count":30,"latest":81,"min":76,"max":88,"mean":82,"avg7":81,"avg30":82}"#,
        "HRV_RMSSD": #"{"count":12,"latest":41,"min":33,"max":52,"mean":42,"avg7":40,"avg30":42}"#,
        "RECOVERY_SCORE": #"{"count":20,"latest":58,"min":54,"max":63,"mean":58,"avg7":57,"avg30":58}"#
    ]

    /// What a 1.50 server sent for a type without a reading.
    private static let empty = #"{"count":0,"latest":null,"min":null,"max":null,"mean":null,"avg7":null,"avg30":null}"#

    /// Every summaries key the app reads, the readings' own keys (BP diastolic
    /// has no kind of its own) and a type the app does not know.
    private static var allKeys: [String] {
        let known = MetricKind.allCases.compactMap(\.availabilitySummaryKey)
        return Array(Set(known + Array(readings.keys) + ["SOME_FUTURE_TYPE"])).sorted()
    }

    private static func map(seedingEmpty: Bool) -> String {
        var entries = readings
        if seedingEmpty {
            for key in allKeys where entries[key] == nil {
                entries[key] = empty
            }
        }
        return "{" + entries.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",") + "}"
    }

    private static func decode<T: Decodable>(_: T.Type, seedingEmpty: Bool, extra: String = "") throws -> T {
        let json = "{\"summaries\":\(map(seedingEmpty: seedingEmpty))\(extra)}"
        return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
    }

    @Test("The 1.50 fixture really seeds every type, the 1.51 one only the readings")
    func fixturesDiffer() throws {
        let old = try Self.decode(MeasurementAvailabilityDTO.self, seedingEmpty: true)
        let new = try Self.decode(MeasurementAvailabilityDTO.self, seedingEmpty: false)
        #expect(old.summaries.count == Self.allKeys.count)
        #expect(new.summaries.count == Self.readings.count)
    }

    @Test("Availability and the 30-day average read the same from both shapes")
    func availabilityMatches() throws {
        let old = try Self.decode(MeasurementAvailabilityDTO.self, seedingEmpty: true)
        let new = try Self.decode(MeasurementAvailabilityDTO.self, seedingEmpty: false)
        let kinds = MeasurementsRepository.kinds(withDataIn: new)
        #expect(MeasurementsRepository.kinds(withDataIn: old) == kinds)
        #expect(kinds.contains(.weight))
        #expect(kinds.contains(.bloodPressure))
        for key in Self.allKeys {
            #expect(old.summaries[key]?.avg30 == new.summaries[key]?.avg30, "avg30 of \(key)")
            #expect((old.summaries[key]?.count ?? 0) == (new.summaries[key]?.count ?? 0), "count of \(key)")
        }
    }

    @Test("The recovery family is the same from both shapes")
    func recoveryMatches() throws {
        let old = try Self.decode(MeasurementAvailabilityDTO.self, seedingEmpty: true, extra: #","recoveryEmpty":null"#)
        let new = try Self.decode(MeasurementAvailabilityDTO.self, seedingEmpty: false, extra: #","recoveryEmpty":null"#)
        let family = RecoveryInsightsRepository.buildFamily(from: new.summaries, recoveryEmpty: new.recoveryEmpty)
        #expect(RecoveryInsightsRepository.buildFamily(from: old.summaries, recoveryEmpty: old.recoveryEmpty) == family)
        #expect(!family.items.isEmpty)
        #expect(family.hrvMeasure() == .hrvRMSSD, "RMSSD without SDNN, with or without an empty SDNN entry")
    }

    @Test("The comprehensive digest reads every type the same from both shapes")
    func digestMatches() throws {
        let old = try Self.decode(ComprehensiveDigest.self, seedingEmpty: true)
        let new = try Self.decode(ComprehensiveDigest.self, seedingEmpty: false)
        for key in Self.allKeys {
            let before = old.summaries?[key]
            let after = new.summaries?[key]
            #expect((before?.count ?? 0) == (after?.count ?? 0), "count of \(key)")
            #expect(before?.latest == after?.latest, "latest of \(key)")
            #expect(before?.avg30 == after?.avg30, "avg30 of \(key)")
        }
        #expect(new.nonEmpty != nil)
    }

    @Test("A 1.51 digest without any reading collapses to nil")
    func emptyDigestIsNil() throws {
        let digest = try JSONDecoder.hlDefault.decode(ComprehensiveDigest.self, from: Data(#"{"summaries":{}}"#.utf8))
        #expect(digest.nonEmpty == nil)
    }
}
