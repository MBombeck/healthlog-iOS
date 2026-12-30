import Foundation
@testable import HealthLog

/// A server whose answers the test gives by hand, one per request in the order
/// they went out. It does not notice a cancelled task, so whether a late answer
/// lands is up to the store alone.
actor HeldSearchAPI: APIClientProtocol {
    private struct Unexpected: Error {}

    private var requests: [CheckedContinuation<RecordSearchAnswer, any Error>] = []
    private var watchers: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    /// Returns once `count` requests have gone out.
    func sent(_ count: Int) async {
        guard requests.count < count else { return }
        await withCheckedContinuation { watchers.append((count, $0)) }
    }

    func answer(_ index: Int, _ result: Result<RecordSearchAnswer, any Error>) {
        requests[index].resume(with: result)
    }

    func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
        let answer = try await withCheckedThrowingContinuation { continuation in
            requests.append(continuation)
            let reached = watchers.filter { $0.count <= requests.count }
            watchers.removeAll { $0.count <= requests.count }
            reached.forEach { $0.continuation.resume() }
        }
        guard let typed = answer as? T else { throw Unexpected() }
        return typed
    }

    func sendVoid(_: APIRequest<EmptyPayload>) async throws {
        throw Unexpected()
    }

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw Unexpected()
    }
}

/// The store's waits: those of a held length last until the test ends them,
/// every other one is over at once. Cancelling ends none of them.
actor HeldWaits {
    private let held: Set<Duration>
    private var waiting: [Duration: [CheckedContinuation<Void, Never>]] = [:]
    private var watchers: [Duration: [CheckedContinuation<Void, Never>]] = [:]

    init(holding held: Set<Duration>) {
        self.held = held
    }

    func wait(_ duration: Duration) async {
        guard held.contains(duration) else { return }
        await withCheckedContinuation { continuation in
            waiting[duration, default: []].append(continuation)
            watchers.removeValue(forKey: duration)?.forEach { $0.resume() }
        }
    }

    /// Returns once a wait of this length has begun.
    func begun(_ duration: Duration) async {
        guard waiting[duration] == nil else { return }
        await withCheckedContinuation { watchers[duration, default: []].append($0) }
    }

    func end(_ duration: Duration) {
        waiting.removeValue(forKey: duration)?.forEach { $0.resume() }
    }
}
