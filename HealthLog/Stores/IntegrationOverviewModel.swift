import Foundation
import Observation

/// The rows of the integrations list as the server sends them (server
/// 1.50.0, feature key `integrations.overview`).
///
/// `overview` stays `nil` without the key, before the first answer and after
/// a failed first read; the screen then shows the list it built before from
/// the provider status routes. A later failed read keeps the last answer.
@MainActor
@Observable
final class IntegrationOverviewModel {
    private(set) var overview: IntegrationOverview?
    /// Whether a read has ended, with or without an answer. Until then a
    /// screen with the key shows neither list, so the old one never flashes.
    private(set) var hasSettled = false

    /// Reads the overview when the server lists the key; clears it when the
    /// key is gone (an account that moved to an older server).
    func load(
        api: APIClientProtocol?,
        isOpen: Bool = ServerFeatureKeys.isOpen(.integrationsOverview)
    ) async {
        defer { hasSettled = true }
        guard isOpen, let api else {
            overview = nil
            return
        }
        if let fresh = try? await IntegrationOverviewRepository(api: api).overview() {
            overview = fresh
        }
    }
}
