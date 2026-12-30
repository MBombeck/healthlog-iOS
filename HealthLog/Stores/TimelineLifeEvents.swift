import Foundation
import Observation

/// The life events behind the timeline's marks and what its empty lanes
/// lack. The marks themselves come with the timeline's answer; this reads a
/// whole event only when the person opens one. Held by ``TimelineStore``, so
/// it goes with the session.
@MainActor
@Observable
final class TimelineLifeEvents {
    /// The lanes that are empty; none until the server said so.
    private(set) var gaps: [TimelineGap] = []

    @ObservationIgnored private let repository: LifeEventsRepository
    /// Whether a write may go out; `false` stops it at the demo notice.
    @ObservationIgnored private let writesAllowed: @MainActor () -> Bool
    @ObservationIgnored private var hasReadGaps = false

    init(repository: LifeEventsRepository, writesAllowed: @escaping @MainActor () -> Bool = { !DemoNotice.intercept() }) {
        self.repository = repository
        self.writesAllowed = writesAllowed
    }

    /// Read once per visit and again after a change. A refusal or a failure
    /// shows nothing: the hints are an extra, never an error.
    func loadGaps(again: Bool = false) async {
        guard again || !hasReadGaps else { return }
        hasReadGaps = true
        do {
            gaps = try await repository.readiness().emptyLanes
        } catch {
            if TimelineStore.isCancellation(error) { hasReadGaps = false }
        }
    }

    /// The whole event behind a mark, `nil` when it is gone or cannot be read.
    func event(id: String) async -> LifeEvent? {
        try? await repository.list().first { $0.id == id }
    }

    /// What a write came to.
    enum Outcome: Equatable {
        case done
        /// The demo stopped it with its own notice.
        case held
        case failed(String)
    }

    /// `landed` hands over the event the server filed, `body` or an earlier try
    /// (``CreateAttempt``).
    func create(
        _ body: LifeEventWrite,
        attempt: CreateAttempt<LifeEventWrite>,
        landed: (LifeEvent) -> Void
    ) async -> Outcome {
        var filed: LifeEvent?
        let outcome = await write(fallback: "lifeEvents.saveFailed") { repository in
            filed = try await attempt.send(body) { try await repository.create($0, idempotencyKey: $1) }
        }
        if let filed { landed(filed) }
        return outcome
    }

    /// An empty edit is no request.
    func update(id: String, _ patch: LifeEventWrite) async -> Outcome {
        guard !patch.isEmpty else { return .done }
        return await write(fallback: "lifeEvents.saveFailed") { try await $0.update(id: id, patch) }
    }

    /// An event that is already gone counts as deleted.
    func delete(id: String) async -> Outcome {
        await write(fallback: "lifeEvents.deleteFailed") { repository in
            do {
                try await repository.delete(id: id)
            } catch let HLError.server(status, _, _) where status == 404 {}
        }
    }

    private func write(
        fallback: String.LocalizationValue,
        _ send: (LifeEventsRepository) async throws -> Void
    ) async -> Outcome {
        guard writesAllowed() else { return .held }
        do {
            try await send(repository)
            return .done
        } catch {
            HLLog.ui.error("Life event write failed: \(LogSanitizer.redact(String(describing: error)))")
            if case let HLError.server(status, _, _) = error, (400 ..< 500).contains(status) {
                return .failed(String(localized: fallback))
            }
            return .failed(HLError.userFacingText(for: error))
        }
    }
}
