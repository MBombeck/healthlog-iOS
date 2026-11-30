import Foundation
import Observation

/// **Server 1.50 B (#195)**: the state behind the series section on
/// Vorsorge. Owned by the section, like ``NextVisitModel``: it lives as long
/// as the open page and never outlives an account switch.
///
/// The section shows only on a server that answered the list: a 404 (server
/// 1.49 and older), a refusal or a failed first read keeps it away, so the page
/// looks exactly as before. A held list stays up while a re-read fails.
@MainActor
@Observable
final class TreatmentSeriesListModel {
    enum Phase: Equatable {
        case hidden
        case loaded([TreatmentSeriesDTO])
    }

    private(set) var phase: Phase = .hidden

    @ObservationIgnored private let fetch: @Sendable () async throws -> [TreatmentSeriesDTO]

    init(fetch: @escaping @Sendable () async throws -> [TreatmentSeriesDTO]) {
        self.fetch = fetch
    }

    convenience init(repository: TreatmentSeriesRepository) {
        self.init(fetch: { try await repository.list() })
    }

    /// Returns whether the read arrived (``LoadFreshness``): a list or a
    /// definite answer of the server, not a request that never got one.
    @discardableResult
    func load() async -> Bool {
        do {
            phase = try await .loaded(fetch())
            return true
        } catch {
            phase = Self.phase(after: error, holding: phase)
            return LoadFreshness.arrived(despite: error)
        }
    }

    /// A 404 says the server has no series: the section goes. Anything else
    /// keeps what is held (nothing on a first read).
    nonisolated static func phase(after error: Error, holding current: Phase) -> Phase {
        TreatmentSeriesCapability.Probe(error: error) == .absent ? .hidden : current
    }
}
