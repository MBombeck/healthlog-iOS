import Foundation

// **Server 1.49.0 — the today read with `ETag` and `HealthLog-As-Of`.**
//
// `GET /api/medications/intake?scope=today` answers with a strong `ETag` and
// with `HealthLog-As-Of`, the server instant the rows were read. Sent back as
// `If-None-Match`, an unchanged list answers `304` without a body and with the
// instant the rows were confirmed current. The instant is what a dose push's
// `asOf` is held against (`ResolvedDose.isNewer(than:listAsOf:)`).

/// What a conditional read answered.
public enum ConditionalAnswer<Value: Sendable>: Sendable {
    /// `200`: the decoded body and the response that carried it.
    case fresh(Value, HTTPURLResponse)
    /// `304`: what the caller holds is current.
    case notModified(HTTPURLResponse)
}

/// A client that hands a `304` to its caller instead of throwing on it. Kept
/// beside ``APIClientProtocol`` so its many test stubs stay as they are; a
/// client without it is read unconditionally.
public protocol APIConditionalReading: Sendable {
    func conditionalRead<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> ConditionalAnswer<T>
}

extension APIClient: APIConditionalReading {
    /// ``send(_:)`` with one difference: a `304` is an answer, not a failure,
    /// and is neither thrown nor written to the failure log.
    public func conditionalRead<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> ConditionalAnswer<T> {
        let started = ContinuousClock.now
        do {
            let (data, response) = try await executeSharingAuthMe(request)
            if response.statusCode == 304 { return .notModified(response) }
            let value = try recordingFailure(method: request.method, path: request.path, response: response, data: data) {
                try ensureSuccess(response: response, data: data)
                return try decodePayload(T.self, data: data, status: response.statusCode)
            }
            return .fresh(value, response)
        } catch {
            EndpointFailureDiagnostics.record(error, method: request.method, path: request.path, since: started)
            throw error
        }
    }
}

/// The last today read this process holds: the rows, their `ETag` and the
/// server instant they were read or last confirmed. In memory only; a cold
/// start reads unconditionally.
struct TodayReadMemory: Sendable {
    var etag: String?
    var intakes: [MedicationIntake]?
    var asOf: Date?
}

extension MedicationsRepository {
    static let todayAsOfHeader = "HealthLog-As-Of"

    /// The today read. With a client that can answer `304` and a list in
    /// memory it goes out with `If-None-Match`; an unchanged list comes back
    /// from memory with the newer `HealthLog-As-Of`.
    func readTodayIntakes() async throws -> [MedicationIntake] {
        let query = [("scope", "today")]
        guard let conditional = api as? APIConditionalReading else {
            let req: APIRequest<[MedicationIntake]> = .get("/api/medications/intake", query: query)
            let rows = try await api.send(req)
            todayRead = TodayReadMemory()
            return rows
        }
        let held = todayRead
        var headers: [String: String] = [:]
        if let etag = held.etag, held.intakes != nil { headers["If-None-Match"] = etag }
        let req = APIRequest<[MedicationIntake]>(
            method: .get, path: "/api/medications/intake", query: query, extraHeaders: headers
        )
        switch try await conditional.conditionalRead(req) {
        case let .fresh(rows, response):
            remember(TodayReadMemory(
                etag: response.value(forHTTPHeaderField: "ETag"),
                intakes: rows,
                asOf: Self.asOf(of: response)
            ))
            return rows
        case let .notModified(response):
            guard let rows = held.intakes else {
                // A 304 nobody asked for: read again without the condition.
                let plain: APIRequest<[MedicationIntake]> = .get("/api/medications/intake", query: query)
                todayRead = TodayReadMemory()
                return try await api.send(plain)
            }
            remember(TodayReadMemory(etag: held.etag, intakes: rows, asOf: Self.asOf(of: response) ?? held.asOf))
            return rows
        }
    }

    /// Two reads can be in flight; the one the server read later stays.
    private func remember(_ read: TodayReadMemory) {
        if let current = todayRead.asOf, let incoming = read.asOf, incoming < current { return }
        todayRead = read
    }

    /// `HealthLog-As-Of` of the today read that returned exactly `rows`, or
    /// `nil` when the server sent none (before 1.49.0) or the memory holds
    /// another list. Asked with the rows so an instant never gets attached to
    /// a list it does not describe.
    public func todayListAsOf(matching rows: [MedicationIntake]) -> Date? {
        guard let held = todayRead.intakes, held == rows else { return nil }
        return todayRead.asOf
    }

    /// Logout and account change: the next account reads unconditionally.
    /// The held list layout goes with it (#204), so the next account
    /// never sees the previous one's order.
    public func forgetTodayRead() {
        todayRead = TodayReadMemory()
        listLayoutHeld = nil
        reminderThresholdsAskedAt = nil
    }

    static func asOf(of response: HTTPURLResponse) -> Date? {
        MedicationIntakeRecordedPush.date(response.value(forHTTPHeaderField: todayAsOfHeader))
    }
}
