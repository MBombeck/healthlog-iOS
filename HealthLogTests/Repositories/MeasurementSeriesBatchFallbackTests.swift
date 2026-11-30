import Foundation
@testable import HealthLog
import Testing

/// Review finding 9a: when the request for several kinds failed, every caller
/// waiting on it got the same error, so one kind the server could not answer
/// (or one entry this build could not decode) took the other seven with it.
/// What a batch leaves open is now asked kind by kind.
@Suite("Measurement series batching: a failure costs only its own kind")
struct MeasurementSeriesBatchFallbackTests {
    /// Answers `?kinds=` and `?kind=` from the two closures and notes each query.
    private final class SeriesAPI: APIClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var noted: [String] = []
        private let batch: @Sendable ([String]) throws -> String
        private let single: @Sendable (String) throws -> String

        init(
            batch: @escaping @Sendable ([String]) throws -> String,
            single: @escaping @Sendable (String) throws -> String
        ) {
            self.batch = batch
            self.single = single
        }

        var queries: [String] {
            lock.withLock { noted }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            let items = Dictionary(request.query, uniquingKeysWith: { first, _ in first })
            let json: String
            if let kinds = items["kinds"] {
                lock.withLock { noted.append("kinds=\(kinds)") }
                json = try batch(kinds.split(separator: ",").map(String.init))
            } else {
                let kind = items["kind"] ?? "?"
                lock.withLock { noted.append("kind=\(kind)") }
                json = try single(kind)
            }
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.canceled
        }
    }

    private static let values: [String: Double] = ["weight": 72, "pulse": 64, "bloodPressure": 122]

    private static func entry(kind: String) -> String {
        let value = values[kind] ?? 1
        let point = #"{"id":"p","at":"2026-11-20T08:00:00.000Z","value":\#(value),"secondary":null}"#
        return #"{"kind":"\#(kind)","unit":"x","points":[\#(point)],"stats":{"mean":\#(value),"min":\#(value),"max":\#(value),"stdDev":0,"count":1}}"#
    }

    private static func envelope(_ entries: [String]) -> String {
        #"{"series":[\#(entries.joined(separator: ","))]}"#
    }

    /// The outcome of one caller: its first value, or `nil` when it failed.
    private func ask(_ batcher: MeasurementSeriesBatcher, _ kinds: [String]) async -> [String: Double?] {
        await withTaskGroup(of: (String, Double?).self) { group in
            for kind in kinds {
                group.addTask {
                    let series = try? await batcher.series(wireKind: kind, days: 30)
                    return (kind, series?.points.first?.value)
                }
            }
            var answers: [String: Double?] = [:]
            for await (kind, value) in group {
                answers[kind] = value
            }
            return answers
        }
    }

    @Test("the request for several kinds fails: each kind is asked on its own, and only the broken one fails")
    func batchFailureFallsBackToSingles() async {
        let api = SeriesAPI(
            batch: { _ in throw HLError.server(status: 500, code: nil, message: "one kind broke the query") },
            single: { kind in
                if kind == "bloodPressure" { throw HLError.server(status: 500, code: nil, message: "still broken") }
                return Self.entry(kind: kind)
            }
        )
        let batcher = MeasurementSeriesBatcher(api: api, batchingOffered: { true })

        let answers = await ask(batcher, ["weight", "pulse", "bloodPressure"])

        #expect(answers["weight"] == .some(72), "weight must not pay for blood pressure")
        #expect(answers["pulse"] == .some(64))
        #expect(answers["bloodPressure"] == .some(nil))
        #expect(api.queries.filter { $0.hasPrefix("kinds=") }.count == 1)
        #expect(Set(api.queries.filter { $0.hasPrefix("kind=") }) == ["kind=weight", "kind=pulse", "kind=bloodPressure"])
    }

    @Test("one entry of the answer does not decode: the others stand, only that kind is asked again")
    func undecodableEntryCostsOnlyItsKind() async {
        let api = SeriesAPI(
            batch: { kinds in
                Self.envelope(kinds.map { $0 == "pulse" ? #"{"kind":"pulse","points":"not a list"}"# : Self.entry(kind: $0) })
            },
            single: { kind in
                // The single route cannot decode it either.
                kind == "pulse" ? #"{"kind":"pulse","points":"not a list"}"# : Self.entry(kind: kind)
            }
        )
        let batcher = MeasurementSeriesBatcher(api: api, batchingOffered: { true })

        let answers = await ask(batcher, ["weight", "pulse", "bloodPressure"])

        #expect(answers["weight"] == .some(72))
        #expect(answers["bloodPressure"] == .some(122))
        #expect(answers["pulse"] == .some(nil), "the kind that does not decode fails alone")
        #expect(api.queries.filter { $0.hasPrefix("kind=") } == ["kind=pulse"], "the decoded kinds are not asked twice")
    }

    @Test("an answer with fewer entries than kinds asked is settled kind by kind")
    func shortAnswerFallsBack() async {
        let api = SeriesAPI(
            batch: { kinds in Self.envelope(kinds.dropLast().map(Self.entry(kind:))) },
            single: { Self.entry(kind: $0) }
        )
        let batcher = MeasurementSeriesBatcher(api: api, batchingOffered: { true })

        let answers = await ask(batcher, ["weight", "pulse"])

        // Which entry is missing is unknown, so no position can be trusted.
        #expect(answers["weight"] == .some(72))
        #expect(answers["pulse"] == .some(64))
        #expect(api.queries.filter { $0.hasPrefix("kind=") }.count == 2)
    }

    @Test("offline: nothing reaches the server, so no kind is asked again")
    func offlineDoesNotFanOut() async {
        let api = SeriesAPI(batch: { _ in throw HLError.offline }, single: { Self.entry(kind: $0) })
        let batcher = MeasurementSeriesBatcher(api: api, batchingOffered: { true })

        let answers = await ask(batcher, ["weight", "pulse"])

        #expect(answers["weight"] == .some(nil))
        #expect(answers["pulse"] == .some(nil))
        #expect(api.queries == ["kinds=weight,pulse"] || api.queries == ["kinds=pulse,weight"])
        #expect(!MeasurementSeriesBatcher.singlesMayAnswer(after: HLError.unauthorized))
        #expect(!MeasurementSeriesBatcher.singlesMayAnswer(after: CancellationError()))
        #expect(MeasurementSeriesBatcher.singlesMayAnswer(after: HLError.decoding("x")))
    }
}
