import CryptoKit
import Foundation

/// **D5 #2 — one `GET /api/auth/me` for everyone who reads it at once.**
///
/// Nine repositories read their own slice of the same route: the module gate,
/// the push relay, the disclaimer, the forced second factor, the setup tour,
/// the server prefs, the coach reasoning and more. Each decoded its projection
/// from a round trip of its own, so a cold start sent the route eight to twelve
/// times, several of them back to back.
///
/// The client now keeps one snapshot of the raw answer. Every plain read of
/// the route joins the request already on the wire (single flight) or reads a
/// 2xx answer younger than ``defaultTTL``; each caller still decodes its own
/// projection from the same bytes, so no repository changes shape.
///
/// What keeps it honest:
///   - **Keyed by the request it answers.** The key hashes the URL and every
///     header the request carries: bearer, selected account, proxy access
///     headers. A token rotation, an account switch, a server switch or a
///     sign-out is a different key and never reads the other one's answer.
///   - **A write ends it.** A non-GET request through the client drops the
///     snapshot before and after it runs and retires a read still on the wire,
///     so a read after a disclaimer ack, a tour stamp or a prefs patch always
///     sees the server's new state. The one exception is the upload of
///     readings, workouts and mood entries (``APIClient/writesLeavingAuthMe``),
///     which the route does not reflect.
///   - **Only plain reads share.** A read with a query, extra headers, the
///     fail-fast or streaming session, or without auth recovery goes to the
///     server on its own, as before.
///   - **Only 2xx is kept.** A failure is shared by the callers that were
///     already waiting on it (they would all have failed the same way) and is
///     not reused afterwards.
struct AuthMeSnapshot {
    static let path = "/api/auth/me"
    static let defaultTTL: Duration = .seconds(10)

    var ttl: Duration = defaultTTL
    var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }

    private(set) var generation: UInt64 = 0
    private var stored: Entry?
    private var inFlight: Flight?

    private struct Entry {
        let key: SHA256Digest
        let storedAt: ContinuousClock.Instant
        let data: Data
        let response: HTTPURLResponse
    }

    private struct Flight {
        let key: SHA256Digest
        let generation: UInt64
        let task: Task<(Data, HTTPURLResponse), Error>
    }

    var isEnabled: Bool {
        ttl > .zero
    }

    func cached(for key: SHA256Digest) -> (Data, HTTPURLResponse)? {
        guard let stored, stored.key == key, now() - stored.storedAt < ttl else { return nil }
        return (stored.data, stored.response)
    }

    func flight(for key: SHA256Digest) -> Task<(Data, HTTPURLResponse), Error>? {
        guard let inFlight, inFlight.key == key, inFlight.generation == generation else { return nil }
        return inFlight.task
    }

    mutating func begin(key: SHA256Digest, task: Task<(Data, HTTPURLResponse), Error>) {
        inFlight = Flight(key: key, generation: generation, task: task)
    }

    /// Lands the answer of the flight that started under `generation`. A
    /// flight a write retired on the way is not stored.
    mutating func finish(key: SHA256Digest, startedIn flightGeneration: UInt64, result: (Data, HTTPURLResponse)?) {
        if let inFlight, inFlight.key == key, inFlight.generation == flightGeneration {
            self.inFlight = nil
        }
        guard flightGeneration == generation, let result,
              (200 ... 299).contains(result.1.statusCode) else { return }
        stored = Entry(key: key, storedAt: now(), data: result.0, response: result.1)
    }

    mutating func invalidate() {
        generation &+= 1
        stored = nil
        inFlight = nil
    }
}

/// **#204 — one request for identical reads on the wire at the same
/// moment.** Two repositories read `GET /api/analytics?slice=summaries`
/// (availability and the recovery family). They share one cache row, which
/// keeps the opening of Insights to one read; this covers what the row
/// cannot, a forced pull-to-refresh beside a plain read. A read that finds
/// the same request already on the wire joins it and decodes its own
/// projection from the same bytes; one that
/// comes a moment later (``holdFor``) reads the answer that just landed. Any
/// write drops both, so a read after a write never gets the answer from
/// before it.
struct SharedReadFlights {
    /// The reads that share. Each is exactly the request two callers send.
    static let routes: [(path: String, query: [String: String])] = [
        ("/api/analytics", ["slice": "summaries"]),
        // The marks of a chart: the same whole record for every page, asked
        // by the landed page and by each neighbour built after it.
        ("/api/insights/context", [:])
    ]

    /// How long a landed 2xx answer serves the next identical read: the two
    /// readers of one opening, not a cache.
    static let holdFor: Duration = .seconds(3)

    private(set) var generation: UInt64 = 0
    private var flights: [SHA256Digest: (generation: UInt64, task: Task<(Data, HTTPURLResponse), Error>)] = [:]
    /// Every read on the wire, also after a write emptied ``flights``.
    private var running: [UUID: Task<(Data, HTTPURLResponse), Error>] = [:]
    private var landed: [SHA256Digest: (at: ContinuousClock.Instant, answer: (Data, HTTPURLResponse))] = [:]

    func recent(for key: SHA256Digest) -> (Data, HTTPURLResponse)? {
        guard let hit = landed[key], ContinuousClock.now - hit.at < Self.holdFor else { return nil }
        return hit.answer
    }

    func flight(for key: SHA256Digest) -> Task<(Data, HTTPURLResponse), Error>? {
        guard let flight = flights[key], flight.generation == generation else { return nil }
        return flight.task
    }

    /// Returns the ticket ``finish(key:ticket:startedIn:answer:)`` hands back.
    mutating func begin(key: SHA256Digest, task: Task<(Data, HTTPURLResponse), Error>) -> UUID {
        let ticket = UUID()
        flights[key] = (generation, task)
        running[ticket] = task
        return ticket
    }

    mutating func finish(
        key: SHA256Digest,
        ticket: UUID,
        startedIn flightGeneration: UInt64,
        answer: (Data, HTTPURLResponse)?
    ) {
        running[ticket] = nil
        if flights[key]?.generation == flightGeneration { flights[key] = nil }
        guard flightGeneration == generation, let answer, (200 ... 299).contains(answer.1.statusCode) else { return }
        landed[key] = (ContinuousClock.now, answer)
    }

    /// After a write: nobody joins these reads any more. They run on for the
    /// callers that wait for them.
    mutating func invalidate() {
        generation &+= 1
        flights.removeAll()
        landed.removeAll()
    }

    /// At the end of the account: the reads themselves end too, those a write
    /// already took out of the registry included.
    mutating func cancelAll() {
        running.values.forEach { $0.cancel() }
        running.removeAll()
        invalidate()
    }
}

extension APIClient {
    /// Writes that never change what `/api/auth/me` answers: the readings,
    /// workouts and mood entries a sync uploads. They do not end the
    /// snapshot, so an upload at launch no longer costs a second read of the
    /// route (#204). Every other write still does.
    nonisolated static let writesLeavingAuthMe = ["/api/measurements", "/api/workouts", "/api/mood-entries"]

    nonisolated static func writeLeavesAuthMe(_ path: String) -> Bool {
        writesLeavingAuthMe.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// The transport every buffered request goes through: `execute`, with
    /// the `/api/auth/me` snapshot in front of plain reads of that route,
    /// identical reads of a shared route joined while on the wire, and both
    /// dropped around a write.
    func executeSharingAuthMe(_ request: APIRequest<some Any>) async throws -> (Data, HTTPURLResponse) {
        guard request.method == .get else {
            sharedReadFlights.invalidate()
            defer { sharedReadFlights.invalidate() }
            guard !Self.writeLeavesAuthMe(request.path) else { return try await execute(request) }
            authMeSnapshot.invalidate()
            defer { authMeSnapshot.invalidate() }
            return try await execute(request)
        }
        if Self.sharesInFlightRead(request) {
            return try await executeJoiningFlight(request)
        }
        guard authMeSnapshot.isEnabled, Self.sharesAuthMeSnapshot(request) else {
            return try await execute(request)
        }
        let key = try authMeSnapshotKey(for: request)
        if let hit = authMeSnapshot.cached(for: key) { return hit }
        if let flight = authMeSnapshot.flight(for: key) { return try await flight.value }

        let generation = authMeSnapshot.generation
        // Unstructured on purpose: the flight belongs to every caller that
        // joins it, so the first caller's cancellation must not fail theirs.
        let task = Task { try await self.execute(request) }
        authMeSnapshot.begin(key: key, task: task)
        do {
            let result = try await task.value
            authMeSnapshot.finish(key: key, startedIn: generation, result: result)
            return result
        } catch {
            authMeSnapshot.finish(key: key, startedIn: generation, result: nil)
            throw error
        }
    }

    /// Joins an identical read already on the wire, or starts the one the
    /// next caller joins (``SharedReadFlights``).
    private func executeJoiningFlight(_ request: APIRequest<some Any>) async throws -> (Data, HTTPURLResponse) {
        let key = try authMeSnapshotKey(for: request)
        if let hit = sharedReadFlights.recent(for: key) { return hit }
        if let flight = sharedReadFlights.flight(for: key) { return try await flight.value }
        let generation = sharedReadFlights.generation
        // Unstructured for the same reason as the snapshot's flight.
        let task = Task { try await self.execute(request) }
        let ticket = sharedReadFlights.begin(key: key, task: task)
        do {
            let answer = try await task.value
            sharedReadFlights.finish(key: key, ticket: ticket, startedIn: generation, answer: answer)
            return answer
        } catch {
            sharedReadFlights.finish(key: key, ticket: ticket, startedIn: generation, answer: nil)
            throw error
        }
    }

    nonisolated static func sharesInFlightRead(_ request: APIRequest<some Any>) -> Bool {
        guard request.method == .get, request.body == nil, request.extraHeaders.isEmpty,
              !request.failFast, !request.streaming, request.allowsAuthenticationRecovery else { return false }
        let query = Dictionary(request.query, uniquingKeysWith: { first, _ in first })
        guard query.count == request.query.count else { return false }
        return SharedReadFlights.routes.contains { $0.path == request.path && $0.query == query }
    }

    /// See ``APIClientProtocol/cancelSharedReads()``.
    public func cancelSharedReads() async {
        sharedReadFlights.cancelAll()
    }

    /// Drops the snapshot. For the write paths that do not run through
    /// ``executeSharingAuthMe(_:)`` (file upload, the coach stream) and for
    /// the logout purge.
    func invalidateAuthMeSnapshot() {
        authMeSnapshot.invalidate()
        sharedReadFlights.invalidate()
    }

    /// Test seam: the snapshot's lifetime and clock. A `ttl` of zero turns
    /// the snapshot off, which is how the start-up count test measures the
    /// client without it.
    func configureAuthMeSnapshot(
        ttl: Duration,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        authMeSnapshot.invalidate()
        authMeSnapshot.ttl = ttl
        authMeSnapshot.now = now
    }

    nonisolated static func sharesAuthMeSnapshot(_ request: APIRequest<some Any>) -> Bool {
        request.method == .get
            && request.path == AuthMeSnapshot.path
            && request.query.isEmpty
            && request.body == nil
            && request.extraHeaders.isEmpty
            && !request.failFast
            && !request.streaming
            && request.allowsAuthenticationRecovery
    }

    /// The hash of the URL and every header the request would go out with.
    /// Only the digest is kept, never the bearer itself.
    private func authMeSnapshotKey(for request: APIRequest<some Any>) throws -> SHA256Digest {
        let built = try buildURLRequest(request)
        var material = built.url?.absoluteString ?? ""
        for (name, value) in (built.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
            material += "\n\(name.lowercased()):\(value)"
        }
        return SHA256.hash(data: Data(material.utf8))
    }
}
