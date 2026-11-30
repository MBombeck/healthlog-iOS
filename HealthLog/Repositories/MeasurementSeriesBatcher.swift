import Foundation

/// **Several series in one request (server 1.50, #204, HealthLog#1552).**
///
/// Home asks for one series per tile and Insights for one per built page;
/// on production each single request took over a second, and eight of them
/// went out side by side. A server that lists
/// ``ServerFeatureKey/seriesKinds`` answers up to eight kinds of one window
/// in one request: `GET /api/measurements/series?kinds=a,b,c&days=N`, the
/// answer `series[]` in the order asked, an empty kind with `points: []`.
///
/// The callers do not change. Each still asks for its own kind (and keeps
/// its own cache row); requests for the same window that arrive within
/// ``window`` are sent together. Without the key every kind goes out on its
/// own, exactly as before. Never gated on the version number.
actor MeasurementSeriesBatcher {
    /// The most kinds one request may name.
    static let maxKinds = 8
    /// How long a request waits for others of the same window.
    static let window: Duration = .milliseconds(20)

    static let path = "/api/measurements/series"

    private struct Waiter {
        let wireKind: String
        let continuation: CheckedContinuation<MeasurementSeries, Error>
    }

    /// `series[]` entry by entry: one that does not decode leaves a gap at
    /// its place and costs only its own kind, not the whole answer.
    private struct Envelope: Decodable {
        let series: [MeasurementSeries?]

        private enum CodingKeys: String, CodingKey {
            case series
        }

        /// Any JSON value: moves the list past an entry that did not decode.
        private struct Skipped: Decodable {}

        init(from decoder: Decoder) throws {
            var entries = try decoder.container(keyedBy: CodingKeys.self).nestedUnkeyedContainer(forKey: .series)
            var series: [MeasurementSeries?] = []
            while !entries.isAtEnd {
                if let entry = try? entries.decode(MeasurementSeries.self) {
                    series.append(entry)
                } else {
                    _ = try entries.decode(Skipped.self)
                    series.append(nil)
                }
            }
            self.series = series
        }
    }

    private let api: APIClientProtocol
    private let batchingOffered: @Sendable () -> Bool
    private let wait: @Sendable (Duration) async -> Void
    private var waiting: [Int: [Waiter]] = [:]

    init(
        api: APIClientProtocol,
        batchingOffered: @escaping @Sendable () -> Bool = { ServerFeatureKeys.isOpen(.seriesKinds) },
        wait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.api = api
        self.batchingOffered = batchingOffered
        self.wait = wait
    }

    /// The series of one kind (its wire name) over `days`.
    func series(wireKind: String, days: Int) async throws -> MeasurementSeries {
        guard batchingOffered() else { return try await single(wireKind: wireKind, days: days) }
        return try await withCheckedThrowingContinuation { continuation in
            enqueue(Waiter(wireKind: wireKind, continuation: continuation), days: days)
        }
    }

    private func enqueue(_ waiter: Waiter, days: Int) {
        let opensBatch = waiting[days, default: []].isEmpty
        waiting[days, default: []].append(waiter)
        if Self.distinctKinds(waiting[days] ?? []).count >= Self.maxKinds {
            let full = waiting.removeValue(forKey: days) ?? []
            Task { await self.send(full, days: days) }
        } else if opensBatch {
            Task {
                await self.wait(Self.window)
                await self.flush(days: days)
            }
        }
    }

    private func flush(days: Int) async {
        guard let batch = waiting.removeValue(forKey: days), !batch.isEmpty else { return }
        await send(batch, days: days)
    }

    /// One request for the kinds of the batch. What it leaves open (the whole
    /// request failed, it answered fewer kinds, one entry did not decode) is
    /// asked kind by kind, so one kind's failure reaches only those who
    /// asked for that kind.
    private func send(_ batch: [Waiter], days: Int) async {
        let kinds = Self.distinctKinds(batch)
        var answers: [String: Result<MeasurementSeries, Error>] = [:]
        if kinds.count > 1 {
            do {
                let together = try await Self.pair(kinds: kinds, with: many(kinds: kinds, days: days))
                answers = together.mapValues { .success($0) }
            } catch {
                guard Self.singlesMayAnswer(after: error) else {
                    for waiter in batch {
                        waiter.continuation.resume(throwing: error)
                    }
                    return
                }
                // Every kind is asked on its own below.
            }
        }
        let open = kinds.filter { answers[$0] == nil }
        await withTaskGroup(of: (String, Result<MeasurementSeries, Error>).self) { group in
            for kind in open {
                group.addTask {
                    do {
                        let series = try await self.single(wireKind: kind, days: days)
                        return (kind, .success(series))
                    } catch {
                        return (kind, .failure(error))
                    }
                }
            }
            for await (kind, answer) in group {
                answers[kind] = answer
            }
        }
        for waiter in batch {
            switch answers[waiter.wireKind] {
            case let .success(series)?:
                waiter.continuation.resume(returning: series)
            case let .failure(error)?:
                waiter.continuation.resume(throwing: error)
            case nil:
                waiter.continuation.resume(throwing: HLError.unknown("series batch left out \(waiter.wireKind)"))
            }
        }
    }

    /// Whether asking kind by kind can do better than the request that just
    /// failed. Not when nothing reaches the server or the session is the
    /// problem: eight more requests would fail the same way.
    nonisolated static func singlesMayAnswer(after error: Error) -> Bool {
        guard let error = error as? HLError else { return !(error is CancellationError) }
        switch error {
        case .offline, .network, .canceled, .unauthorized, .rateLimited, .serverNotConfigured:
            return false
        default:
            return true
        }
    }

    private func single(wireKind: String, days: Int) async throws -> MeasurementSeries {
        let req: APIRequest<MeasurementSeries> = .get(
            Self.path,
            query: [("kind", wireKind), ("days", String(days))]
        )
        return try await api.send(req)
    }

    private func many(kinds: [String], days: Int) async throws -> [MeasurementSeries?] {
        let req: APIRequest<Envelope> = .get(
            Self.path,
            query: [("kinds", kinds.joined(separator: ",")), ("days", String(days))]
        )
        return try await api.send(req).series
    }

    /// Each kind once, in the order first asked.
    private static func distinctKinds(_ batch: [Waiter]) -> [String] {
        var seen: Set<String> = []
        return batch.map(\.wireKind).filter { seen.insert($0).inserted }
    }

    /// The answer's entries by the kind asked at the same position: the
    /// contract is the order of the request, not the entry's own `kind`. A
    /// gap (an entry that did not decode) leaves its kind out.
    nonisolated static func pair(kinds: [String], with series: [MeasurementSeries?]) throws -> [String: MeasurementSeries] {
        guard kinds.count == series.count else {
            throw HLError.unknown("series batch answered \(series.count) of \(kinds.count) kinds")
        }
        var paired: [String: MeasurementSeries] = [:]
        for (kind, entry) in zip(kinds, series) {
            paired[kind] = entry
        }
        return paired
    }
}
