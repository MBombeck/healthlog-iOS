import Foundation
@testable import HealthLog
import Testing

/// **The fast date reader answers exactly what the formatters answer.**
///
/// #204: `WireDate` reads the usual spellings itself and leaves the rest
/// to the `ISO8601DateFormatter` pair and the day-key formatter that read
/// every date before. Each test compares the two, down to the last bit of the
/// `Double`, so a cursor or a cache row built from a date stays the same.
@Suite("Wire dates: the fast reader against the formatters")
struct WireDateTests {
    /// The readers as they stood before `WireDate`.
    private static func formatterInstant(_ raw: String) -> Date? {
        ISO8601DateFormatter.fractional.date(from: raw) ?? ISO8601DateFormatter.plain.date(from: raw)
    }

    private static func formatterInstantOrDayKey(_ raw: String) -> Date? {
        formatterInstant(raw) ?? DateFormatter.hlDayKey.date(from: raw)
    }

    private static func bits(_ date: Date?) -> UInt64? {
        date?.timeIntervalSinceReferenceDate.bitPattern
    }

    private static func differs(_ raw: String) -> Bool {
        bits(WireDate.instant(raw)) != bits(formatterInstant(raw))
            || bits(WireDate.instantOrDayKey(raw)) != bits(formatterInstantOrDayKey(raw))
    }

    @Test("edge spellings, valid and not", arguments: [
        // Fractions: one to nine digits are cut to milliseconds, never rounded.
        "2026-05-15T10:30:00.1Z", "2026-05-15T10:30:00.12Z", "2026-05-15T10:30:00.123Z",
        "2026-05-15T10:30:00.1239Z", "2026-05-15T10:30:00.0005Z", "2026-05-15T10:30:00.999999999Z",
        "2026-05-15T10:30:00.1234567891Z", "2026-05-15T10:30:00.Z", "2026-05-15T10:30:00,123Z",
        // Offsets.
        "2026-05-15T10:30:00Z", "2026-05-15T10:30:00+00:00", "2026-05-15T10:30:00-00:00",
        "2026-05-15T10:30:00.5+02:00", "2026-05-15T10:30:00-05:30", "2026-05-15T10:30:00+14:00",
        "2026-05-15T10:30:00+0200", "2026-05-15T10:30:00+02", "2026-05-15T10:30:00+24:00",
        "2026-05-15T10:30:00+02:60", "2026-05-15T10:30:00",
        // Leap days, turns of the year, days that do not exist.
        "2024-02-29T23:59:59.999Z", "2026-02-29T00:00:00Z", "2100-02-29", "2000-02-29", "2026-02-31T10:00:00Z",
        "2026-12-31T23:59:59.999Z", "2027-01-01T00:00:00+01:00", "1969-12-31T23:59:59.999Z",
        "2026-13-01T00:00:00Z", "2026-05-00T00:00:00Z", "2026-04-31",
        // Clock changes of Berlin: the wall time means nothing beside an offset.
        "2026-03-29T02:30:00+01:00", "2026-10-25T02:30:00+02:00", "2026-10-25T02:30:00+01:00",
        // Hour 24, second 60.
        "2026-05-15T24:00:00Z", "2026-05-15T23:60:00Z", "2026-12-31T23:59:60Z",
        // Day keys.
        "2026-05-15", "2024-02-29", "2026-02-29", "2026-5-1", "2026-05-15x", "1900-01-01", "1899-12-31", "1582-10-10",
        // Not dates, and the formatters' own leniency.
        "", " ", "null", "0", " 2026-05-15T10:30:00Z", "2026-05-15T10:30:00Z ", "2026-05-15T10:30:00Zx",
        "2026-05-15 10:30:00Z", "2026-05-15t10:30:00z", "2026-05-15T10:30Z", "2026-05-15\u{0}", "２026-05-15"
    ])
    func edgeSpellings(raw: String) {
        #expect(!Self.differs(raw), "\(raw): \(String(describing: WireDate.instantOrDayKey(raw)))")
    }

    @Test("generated spellings, a fixed sequence")
    func generatedSpellings() {
        var random = SplitMix(state: 204)
        let offsets = ["Z", "Z", "+00:00", "+01:00", "+02:00", "-05:30", "+05:45", "+14:00", "-12:00", "+23:59", "+24:00", "+0200", "z", ""]
        func padded(_ value: Int, _ width: Int = 2) -> String {
            let text = String(value)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        var different: [String] = []
        for _ in 0 ..< 4000 {
            let digits = Int.random(in: 0 ... 10, using: &random)
            let fraction = digits == 0 ? "" : "." + (0 ..< digits).map { _ in String(Int.random(in: 0 ... 9, using: &random)) }.joined()
            let day = padded(Int.random(in: 1890 ... 2110, using: &random), 4)
                + "-" + padded(Int.random(in: 0 ... 13, using: &random))
                + "-" + padded(Int.random(in: 0 ... 32, using: &random))
            let raw = day
                + "T" + padded(Int.random(in: 0 ... 24, using: &random))
                + ":" + padded(Int.random(in: 0 ... 60, using: &random))
                + ":" + padded(Int.random(in: 0 ... 60, using: &random))
                + fraction + (offsets.randomElement(using: &random) ?? "Z")
            for candidate in [raw, day] where Self.differs(candidate) {
                different.append(candidate)
            }
        }
        #expect(different.isEmpty, "read differently: \(different.prefix(5))")
    }

    @Test("the usual spellings never reach a formatter")
    func usualSpellingsAreFast() {
        for raw in ["2026-05-15T10:30:00.123Z", "2026-05-15T10:30:00Z", "2026-05-15T10:30:00.123456+02:00"] {
            #expect(WireDate.fast(raw, dayKey: false) != nil, "\(raw)")
        }
        #expect(WireDate.fast("2026-05-15", dayKey: true) != nil)
        #expect(WireDate.fast("2026-05-15", dayKey: false) == nil, "a day is no instant")
    }

    @Test("the strategies still refuse what they refused, with the same error")
    func decodingErrors() {
        let strict = JSONDecoder()
        strict.dateDecodingStrategy = .iso8601WithFractional
        func failure(_ decoder: JSONDecoder, _ json: String) -> DecodingError? {
            do {
                _ = try decoder.decode([Date].self, from: Data(json.utf8))
                return nil
            } catch {
                return error as? DecodingError
            }
        }
        for json in [#"[""]"#, #"["gestern"]"#, #"["2026-05-15T10:30:00"]"#] {
            guard case let .dataCorrupted(context) = failure(.hlDefault, json) else {
                Issue.record("\(json) was not refused as corrupted")
                continue
            }
            #expect(context.debugDescription.hasPrefix("Invalid date format"))
        }
        guard case .valueNotFound = failure(.hlDefault, "[null]") else {
            Issue.record("null is a missing value")
            return
        }
        guard case .typeMismatch = failure(.hlDefault, "[1]") else {
            Issue.record("a number is the wrong type")
            return
        }
        #expect(failure(strict, #"["2026-05-15"]"#) != nil, "the strict strategy takes no day key")
        #expect(failure(.hlDefault, #"["2026-05-15"]"#) == nil)
    }

    /// The gain the change is for, as a ratio so a slow or loaded machine
    /// cannot turn it red: a list of 400 readings with three dates each.
    @Test("a list of readings decodes several times faster than through the formatters")
    func listDecodesFaster() throws {
        struct Row: Decodable {
            let value: Double
            let measuredAt: Date
            let createdAt: Date
            let updatedAt: Date
        }
        let row = #"{"value":71.5,"measuredAt":"2026-05-15T10:30:00.123Z","createdAt":"2026-05-15T10:30:01Z","updatedAt":"2026-05-15T10:30:02Z"}"#
        let body = Data("[\(Array(repeating: row, count: 400).joined(separator: ","))]".utf8)
        let before = JSONDecoder()
        before.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            guard let date = try Self.formatterInstantOrDayKey(container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "no date")
            }
            return date
        }
        func cpu(_ decoder: JSONDecoder) throws -> UInt64 {
            var best = UInt64.max
            for _ in 0 ..< 3 {
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                #expect(try decoder.decode([Row].self, from: body).count == 400)
                best = min(best, clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
            }
            return best
        }
        let slow = try cpu(before)
        let fast = try cpu(.hlDefault)
        #expect(fast * 3 < slow, "formatters \(slow / 1000) µs, now \(fast / 1000) µs")
    }
}

/// A small fixed-seed generator, so a failure names the same spelling again.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
