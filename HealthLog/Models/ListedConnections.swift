import Foundation

/// The connections `GET /api/integrations/status` lists, for the list a
/// server without the overview (before 1.50.0) gets. Only whether a source is
/// connected and its ``ConnectionHealth``.
///
/// Google Health, Garmin and Dawarich came to the server one after another:
/// a source it does not list has no row. An entry that does not decode is
/// skipped rather than failing the read.
struct ListedConnections: Decodable, Sendable {
    struct Entry: Decodable, Sendable, Equatable {
        let integration: String?
        let connected: Bool
        let health: ConnectionHealth?

        init(integration: String?, connected: Bool, health: ConnectionHealth?) {
            self.integration = integration
            self.connected = connected
            self.health = health
        }

        private enum CodingKeys: String, CodingKey {
            case integration, connected, health
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            integration = try? c.decodeIfPresent(String.self, forKey: .integration)
            connected = (try? c.decodeIfPresent(Bool.self, forKey: .connected)) ?? false
            health = ConnectionHealth.tolerant(from: c, forKey: .health)
        }
    }

    let integrations: [Entry]

    private enum CodingKeys: String, CodingKey {
        case integrations
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        integrations = (try? c.decodeIfPresent([Entry].self, forKey: .integrations)) ?? []
    }

    func entry(_ provider: ConnectionProvider) -> Entry? {
        integrations.first { $0.integration == provider.rawValue }
    }
}
