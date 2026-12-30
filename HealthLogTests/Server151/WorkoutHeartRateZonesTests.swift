import Foundation
@testable import HealthLog
import Testing

/// #372: Apple's own workout zones, on the wire and in the zone bar.
@Suite("Apple's workout zones (#372)")
struct WorkoutHeartRateZonesTests {
    private static func zones(_ seconds: [Double], source: WorkoutHeartRateZones.Source = .user) -> WorkoutHeartRateZones? {
        let last = seconds.count - 1
        return WorkoutHeartRateZones(source: source, readings: seconds.enumerated().map { index, seconds in
            .init(
                low: index == 0 ? nil : 100 + Double(index) * 10,
                high: index == last ? nil : 110 + Double(index) * 10,
                seconds: seconds
            )
        })
    }

    private static func defaults(_ capabilities: [String]) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "zones-\(UUID().uuidString)"))
        defaults.set(capabilities, forKey: KnownServerVersion.capabilitiesDefaultsKey)
        return defaults
    }

    @Test("numbered from the lowest up, open at both ends, whole seconds")
    func reading() throws {
        let zones = try #require(Self.zones([60.4, 0, 12.6]))
        #expect(zones.zones == [
            .init(zone: 1, lowBpm: nil, highBpm: 110, seconds: 60),
            .init(zone: 2, lowBpm: 110, highBpm: 120, seconds: 0),
            .init(zone: 3, lowBpm: 120, highBpm: nil, seconds: 13)
        ])
        #expect(Self.zones([0, 0, 0]) == nil)
        #expect(Self.zones([]) == nil)
        #expect(Self.zones([10, -1, 0]) == nil)
        #expect(Self.zones([10, .nan, 0]) == nil)
        // HealthKit's exact limits, one decimal kept; a limit of 0 is none.
        let exact = WorkoutHeartRateZones(source: .system, readings: [
            .init(low: 0, high: 136.84, seconds: 5), .init(low: 136.84, high: 147.6, seconds: 0), .init(low: 147.6, high: nil, seconds: 0)
        ])
        #expect(exact?.zones.first == .init(zone: 1, lowBpm: nil, highBpm: 136.8, seconds: 5))
    }

    @Test("zones the server would refuse stay here, the workout goes out without them")
    func refusedShapes() throws {
        let on = try Self.defaults([WorkoutHeartRateZones.capability])
        func sendable(_ limits: [(Double?, Double?)], seconds: Int = 60) -> Bool {
            WorkoutHeartRateZones(source: .app, zones: limits.enumerated().map { index, limit in
                .init(zone: index + 1, lowBpm: limit.0, highBpm: limit.1, seconds: seconds)
            }).sendable(defaults: on) != nil
        }
        #expect(sendable([(nil, 110), (110, 120), (120, nil)]))
        #expect(sendable([(nil, 110), (112, 120), (125, 300)]))
        #expect(sendable([(nil, 110), (110, 110), (110, nil)]), "narrow zones that round to one limit are allowed")
        #expect(!sendable([(nil, 110), (105, 120), (120, nil)]))
        #expect(!sendable([(120, nil), (110, 120), (nil, 110)]))
        #expect(!sendable([(nil, 110), (110, 120), (120, 301)]))
        #expect(!sendable([(nil, 110), (110, 120), (120, nil)], seconds: 604_801))
    }

    @Test("sent only with the key, and only in Apple's three to nine zones")
    func sending() throws {
        let on = try Self.defaults([WorkoutHeartRateZones.capability])
        let off = try Self.defaults([])
        let five = try #require(Self.zones([1, 2, 3, 4, 5]))
        #expect(five.sendable(defaults: on) == five)
        #expect(five.sendable(defaults: off) == nil)
        #expect(Self.zones(Array(repeating: 1, count: 3))?.sendable(defaults: on) != nil)
        #expect(Self.zones(Array(repeating: 1, count: 9))?.sendable(defaults: on) != nil)
        #expect(Self.zones(Array(repeating: 1, count: 2))?.sendable(defaults: on) == nil)
        #expect(Self.zones(Array(repeating: 1, count: 10))?.sendable(defaults: on) == nil)
    }

    private static let workout = WorkoutIngestDTO(
        sportType: "running",
        startedAt: Date(timeIntervalSince1970: 1_790_000_000),
        endedAt: Date(timeIntervalSince1970: 1_790_001_800),
        stepCount: 4000,
        externalId: "hk-1"
    )

    @Test("the zones ride in their own field, never in WHOOP's, and survive the outbox and a dropped route")
    func wire() throws {
        let plain = try #require(String(bytes: JSONEncoder.hlBatch.encode(Self.workout), encoding: .utf8))
        #expect(!plain.contains("heartRateZones"))

        let zones = try #require(Self.zones([60, 30, 10]))
        let dto = try #require(WorkoutHealthKitMappingDisposition.notRequested(Self.workout).withZones(zones).dto)
        #expect(dto.withRoute(nil).heartRateZones == zones)
        #expect(dto.withRoute(nil).stepCount == 4000)
        let data = try JSONEncoder.hlBatch.encode(dto)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["metadata"] == nil)
        let wire = try #require(json["heartRateZones"] as? [String: Any])
        #expect(wire["source"] as? String == "user")
        let first = try #require((wire["zones"] as? [[String: Any]])?.first)
        #expect(first["zone"] as? Int == 1)
        #expect(first["seconds"] as? Int == 60)
        #expect(first["highBpm"] as? Double == 110)
        #expect(first["lowBpm"] == nil)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(WorkoutIngestDTO.self, from: data) == dto)
        #expect(WorkoutHealthKitMappingDisposition.skipped.withZones(zones) == .skipped)
    }

    // MARK: - The bar

    private static func detail(_ zones: String) throws -> WorkoutListEntryDTO {
        try JSONDecoder.hlDefault.decode(WorkoutListEntryDTO.self, from: Data(#"""
        {"id":"w-1","sportType":"running","startedAt":"2026-12-01T07:00:00Z","endedAt":"2026-12-01T07:30:00Z",
         "durationSec":1800,"source":"APPLE_HEALTH","externalId":"hk-1","canonicalId":"w-1","zones":\#(zones)}
        """#.utf8))
    }

    private static let server = #"""
    {"model":"tanaka","hrMax":180,"zones":[
      {"zone":1,"lowBpm":90,"highBpm":108,"seconds":100},{"zone":2,"lowBpm":108,"highBpm":126,"seconds":200},
      {"zone":3,"lowBpm":126,"highBpm":144,"seconds":0},{"zone":4,"lowBpm":144,"highBpm":162,"seconds":50},
      {"zone":5,"lowBpm":162,"highBpm":null,"seconds":10}]}
    """#

    @Test("Apple's zones come before the server's and name their origin; without them all stays as it was")
    func precedence() throws {
        let workout = try Self.detail(Self.server)
        let before = WorkoutDetailView.resolvedZones(from: workout)
        #expect(WorkoutDetailView.resolvedZones(from: workout, apple: nil) == before)
        #expect(before.map(\.index) == [1, 2, 4, 5])
        #expect(before.allSatisfy { $0.ramp == nil })
        #expect(WorkoutDetailView.zonesOrigin(from: workout, apple: nil) == nil)

        let apple = try #require(Self.zones([60, 0, 30, 10]))
        let shown = WorkoutDetailView.resolvedZones(from: workout, apple: apple)
        #expect(shown.map(\.label) == ["Z1", "Z3", "Z4"])
        #expect(shown.map(\.seconds) == [60, 30, 10])
        #expect(WorkoutDetailView.zonesOrigin(from: workout, apple: apple) == "workout.zones.origin.user")
    }

    private static func served(_ zones: String) throws -> WorkoutListEntryDTO {
        try JSONDecoder.hlDefault.decode(WorkoutListEntryDTO.self, from: Data(#"""
        {"id":"w-1","sportType":"running","startedAt":"2026-12-01T07:00:00Z","endedAt":"2026-12-01T07:30:00Z",
         "durationSec":1800,"source":"APPLE_HEALTH","externalId":"hk-1","zones":\#(server),"heartRateZones":\#(zones)}
        """#.utf8))
    }

    @Test("Apple's zones from the server stand where the phone has none, up to nine of them")
    func serverNine() throws {
        let bands = (1 ... 9).map { #"{"zone":\#($0),"seconds":60}"# }.joined(separator: ",")
        let workout = try Self.served(#"{"source":"system","zones":[\#(bands)]}"#)
        let shown = WorkoutDetailView.resolvedZones(from: workout, apple: nil)
        #expect(shown.count == 9)
        #expect(Set(shown.compactMap(\.ramp)).count == 9)
        #expect(WorkoutDetailView.zonesOrigin(from: workout, apple: nil) == "workout.zones.origin.system")
    }

    @Test("no zones and zones this build cannot read leave the server's own, and the workout stays")
    func unreadable() throws {
        for zones in ["null", #"{"source":"watch","zones":[]}"#, #""later""#] {
            let workout = try Self.served(zones)
            #expect(workout.heartRateZones == nil)
            #expect(WorkoutDetailView.resolvedZones(from: workout, apple: nil).map(\.index) == [1, 2, 4, 5])
            #expect(WorkoutDetailView.zonesOrigin(from: workout, apple: nil) == nil)
        }
    }

    @Test("three zones from Apple Health look the same from the server as from the phone")
    func serverThree() throws {
        let bands = (1 ... 3).map { #"{"zone":\#($0),"seconds":60}"# }.joined(separator: ",")
        let workout = try Self.served(#"{"source":"user","zones":[\#(bands)]}"#)
        let apple = try #require(Self.zones([60, 60, 60]))
        let fromServer = WorkoutDetailView.resolvedZones(from: workout, apple: nil)
        #expect(fromServer.map(\.ramp) == [1, 3, 5])
        #expect(fromServer == WorkoutDetailView.resolvedZones(from: workout, apple: apple))
    }

    @Test("the ramp runs from easy to hard for any number of zones", arguments: 2 ... 9)
    func ramp(count: Int) {
        let places = (1 ... count).map { HRZone.ramp($0, of: count) }
        #expect(places.first == 1)
        #expect(places.last == 5)
        #expect(zip(places, places.dropFirst()).allSatisfy { $0 < $1 })
        if count == 5 { #expect(places == [1, 2, 3, 4, 5]) }
    }
}
