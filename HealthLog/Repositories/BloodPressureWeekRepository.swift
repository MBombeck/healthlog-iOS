import Foundation

/// What the blood pressure week asks of the server. A seam, so the model and
/// the capture sheet are tested without a network.
public protocol BloodPressureWeekServing: Sendable {
    /// The running week, else the one finished last; `nil` without one.
    func current() async throws -> BloodPressureWeek?
    func start(_ start: BloodPressureWeekStart, idempotencyKey: IdempotencyKey) async throws -> BloodPressureWeek?
    func end(id: String) async throws
}

/// `/api/measurements/blood-pressure/home-week` (#308), only behind
/// ``ServerFeatureKey/bloodPressureWeek``.
///
/// Thin like ``BloodPressureTimeOfDayRepository``: no cache, because every
/// reading of the day changes the answer, and no outbox, because a week that
/// starts later than the person thinks would be a wrong week.
public actor BloodPressureWeekRepository: BloodPressureWeekServing {
    public static let path = "/api/measurements/blood-pressure/home-week"
    /// `409` on a start while a week still runs.
    static let alreadyActiveCode = "bpHomeWeek.alreadyActive"
    /// `409` and `404` on an end: the week is over, or gone.
    static let notActiveCode = "bpHomeWeek.notActive"
    static let notFoundCode = "bpHomeWeek.notFound"

    private let api: APIClientProtocol

    public init(api: APIClientProtocol) {
        self.api = api
    }

    public func current() async throws -> BloodPressureWeek? {
        let request: APIRequest<BloodPressureWeekEnvelope> = .get(Self.path)
        return try await api.send(request).week
    }

    public func start(_ start: BloodPressureWeekStart, idempotencyKey: IdempotencyKey) async throws -> BloodPressureWeek? {
        let request: APIRequest<BloodPressureWeekEnvelope> = try .post(Self.path, body: start, idempotencyKey: idempotencyKey)
        return try await api.send(request).week
    }

    public func end(id: String) async throws {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let request = APIRequest<BloodPressureWeekEnvelope>(method: .post, path: "\(Self.path)/\(encoded)/cancel")
        _ = try await api.send(request)
    }
}
