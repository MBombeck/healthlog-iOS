import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Server 1.50 (#204, HealthLog#1552): series of one window go out in one
/// `?kinds=` request against a server that lists `measurements.series-kinds`,
/// and one by one against every other server.
@Suite("Measurement series batching", .serialized, .mockURLSession)
struct MeasurementSeriesBatcherTests {
    private final class Queries: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []

        func note(_ query: String) {
            lock.withLock { storage.append(query) }
        }

        var all: [String] {
            lock.withLock { storage }
        }
    }

    /// One series entry; `value` tells the kinds apart, `nil` is an empty kind.
    private static func entry(kind: String, value: Double?) -> String {
        let points = value.map { #"[{"id":"p","at":"2026-11-20T08:00:00.000Z","value":\#($0),"secondary":null}]"# } ?? "[]"
        let stat = value ?? 0
        let count = value == nil ? 0 : 1
        return #"{"kind":"\#(kind)","unit":"x","points":\#(points),"stats":{"mean":\#(stat),"min":\#(stat),"max":\#(stat),"stdDev":0,"count":\#(count)}}"#
    }

    private static let values: [String: Double] = ["weight": 72, "pulse": 64, "bloodPressure": 122]

    /// Answers `?kind=` with one entry and `?kinds=` with `series[]` in the
    /// order asked; a kind without a value comes back empty.
    private func install(_ queries: Queries) {
        MockURLProtocol.install { request in
            let url = request.url!
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            queries.note(url.query ?? "")
            let body: String
            if let kinds = items.first(where: { $0.name == "kinds" })?.value {
                let entries = kinds.split(separator: ",").map { Self.entry(kind: String($0), value: Self.values[String($0)]) }
                body = #"{"data":{"series":[\#(entries.joined(separator: ","))]},"error":null}"#
            } else {
                let kind = items.first { $0.name == "kind" }?.value ?? "?"
                body = #"{"data":\#(Self.entry(kind: kind, value: Self.values[kind])),"error":null}"#
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
    }

    private func makeBatcher(offered: Bool) -> MeasurementSeriesBatcher {
        let api = APIClient(
            environment: AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local"),
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.0",
                buildNumber: "1"
            ),
            keychain: InMemoryKeychain(),
            sessionConfiguration: .mock()
        )
        return MeasurementSeriesBatcher(api: api, batchingOffered: { offered })
    }

    @Test("without the feature key every kind goes out on its own")
    func gatedOffSendsSingles() async throws {
        let queries = Queries()
        install(queries)
        let batcher = makeBatcher(offered: false)
        async let weight = batcher.series(wireKind: "weight", days: 30)
        async let pulse = batcher.series(wireKind: "pulse", days: 30)
        let answers = try await [weight, pulse]
        #expect(answers.map { $0.points.first?.value } == [72, 64])
        #expect(queries.all.count == 2)
        #expect(queries.all.allSatisfy { $0.contains("kind=") && !$0.contains("kinds=") })
    }

    @Test("with the key the kinds of one window share a request, each answered by its place")
    func batchesInRequestOrder() async throws {
        let queries = Queries()
        install(queries)
        let batcher = makeBatcher(offered: true)
        async let pressure = batcher.series(wireKind: "bloodPressure", days: 30)
        async let pulse = batcher.series(wireKind: "pulse", days: 30)
        async let weight = batcher.series(wireKind: "weight", days: 30)
        let answers = try await [pressure, pulse, weight]
        #expect(answers.map { $0.points.first?.value } == [122, 64, 72])
        #expect(queries.all.count == 1, "three kinds of one window went out as \(queries.all)")
        let kinds = try #require(queries.all.first.flatMap { query in
            URLComponents(string: "?\(query)")?.queryItems?.first { $0.name == "kinds" }?.value
        })
        #expect(Set(kinds.split(separator: ",").map(String.init)) == ["bloodPressure", "pulse", "weight"])
        #expect(queries.all.first?.contains("kind=") == false, "kind and kinds were sent together")
    }

    @Test("an answer is paired with the kinds by position, whatever the entries call themselves")
    func pairsByPosition() throws {
        let decoder = JSONDecoder.hlDefault
        let first = try decoder.decode(MeasurementSeries.self, from: Data(Self.entry(kind: "weight", value: 1).utf8))
        let second = try decoder.decode(MeasurementSeries.self, from: Data(Self.entry(kind: "weight", value: 2).utf8))
        let paired = try MeasurementSeriesBatcher.pair(kinds: ["pulse", "weight"], with: [first, second])
        #expect(paired["pulse"]?.points.first?.value == 1)
        #expect(paired["weight"]?.points.first?.value == 2)
        #expect(throws: (any Error).self) {
            try MeasurementSeriesBatcher.pair(kinds: ["pulse", "weight"], with: [first])
        }
    }

    @Test("an empty kind comes back as an empty series, not as a failure")
    func emptyKindIsAnAnswer() async throws {
        let queries = Queries()
        install(queries)
        let batcher = makeBatcher(offered: true)
        async let weight = batcher.series(wireKind: "weight", days: 30)
        async let boneMass = batcher.series(wireKind: "boneMass", days: 30)
        let answers = try await [weight, boneMass]
        #expect(answers[0].points.count == 1)
        #expect(answers[1].points.isEmpty)
        #expect(queries.all.count == 1)
    }

    @Test("different windows do not share a request, and the same kind is named once")
    func windowsAndDuplicates() async throws {
        let queries = Queries()
        install(queries)
        let batcher = makeBatcher(offered: true)
        async let month = batcher.series(wireKind: "weight", days: 30)
        async let monthAgain = batcher.series(wireKind: "weight", days: 30)
        async let pulse = batcher.series(wireKind: "pulse", days: 30)
        async let quarter = batcher.series(wireKind: "weight", days: 90)
        _ = try await [month, monthAgain, pulse, quarter]
        #expect(queries.all.count == 2)
        #expect(queries.all.contains { $0.contains("days=90") && $0.contains("kind=weight") })
        let batch = try #require(queries.all.first { $0.contains("kinds=") })
        #expect(batch.components(separatedBy: "weight").count == 2, "weight was named twice in \(batch)")
    }

    @Test("more than eight kinds are split over requests of at most eight")
    func splitsAtEight() async throws {
        let queries = Queries()
        install(queries)
        let batcher = makeBatcher(offered: true)
        let kinds = (0 ..< 11).map { "kind\($0)" }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for kind in kinds {
                group.addTask { _ = try await batcher.series(wireKind: kind, days: 30) }
            }
            try await group.waitForAll()
        }
        let sizes = queries.all.map { query -> Int in
            let items = URLComponents(string: "?\(query)")?.queryItems ?? []
            return items.first { $0.name == "kinds" }?.value?.split(separator: ",").count ?? 1
        }
        #expect(sizes.reduce(0, +) == 11)
        #expect(sizes.allSatisfy { $0 <= MeasurementSeriesBatcher.maxKinds })
    }
}

// swiftlint:enable force_unwrapping
