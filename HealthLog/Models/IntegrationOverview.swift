import Foundation

/// `GET /api/integrations/overview` (server 1.50.0, #203, feature key
/// `integrations.overview`): one row per data source and delivery channel,
/// always all of them, sources first, in display order.
///
/// The app renders the rows as served: the order, the status word, the
/// reason and what the "Add" list offers. Nothing here is derived from the
/// older per-provider status reads.
public struct IntegrationOverview: Decodable, Sendable, Equatable {
    public let items: [IntegrationOverviewItem]

    public init(items: [IntegrationOverviewItem]) {
        self.items = items
    }

    private enum CodingKeys: String, CodingKey {
        case items
    }

    /// A row that does not decode (no `key`) is left out; the rest stays.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try container.decode([FailableItem].self, forKey: .items)
        items = rows.compactMap(\.item)
    }

    private struct FailableItem: Decodable {
        let item: IntegrationOverviewItem?

        init(from decoder: any Decoder) throws {
            item = try? IntegrationOverviewItem(from: decoder)
        }
    }
}

/// One row of the overview. Tolerant field by field: a word this build does
/// not know is kept as sent and reads as "unknown" where a rule asks.
public struct IntegrationOverviewItem: Decodable, Sendable, Equatable, Identifiable {
    /// `withings`, `telegram`, `apns`, or a key a newer server added.
    public let key: String
    /// `source` or `channel` as sent.
    public let group: String
    public let setUp: Bool
    /// `active`, `error`, `off`; `nil` exactly when ``setUp`` is false.
    public let status: String?
    /// A connection-health reason or one of the overview's own codes.
    public let reason: String?
    /// The last successful sync of a source, the last delivered message of a
    /// channel.
    public let lastAt: Date?
    /// Whether the server can offer it to this account. Always false for
    /// `apns`.
    public let offered: Bool
    /// `own_credentials`, or `nil`.
    public let setupNote: String?

    public var id: String {
        key
    }

    public init(
        key: String,
        group: String,
        setUp: Bool,
        status: String? = nil,
        reason: String? = nil,
        lastAt: Date? = nil,
        offered: Bool = true,
        setupNote: String? = nil
    ) {
        self.key = key
        self.group = group
        self.setUp = setUp
        self.status = status
        self.reason = reason
        self.lastAt = lastAt
        self.offered = offered
        self.setupNote = setupNote
    }

    private enum CodingKeys: String, CodingKey {
        case key, group, setUp, status, reason, lastAt, offered, setupNote
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        group = (try? container.decode(String.self, forKey: .group)) ?? ""
        setUp = (try? container.decode(Bool.self, forKey: .setUp)) ?? false
        status = try? container.decodeIfPresent(String.self, forKey: .status)
        reason = try? container.decodeIfPresent(String.self, forKey: .reason)
        lastAt = try? container.decodeIfPresent(Date.self, forKey: .lastAt)
        // A row without `offered` is never put on the "Add" list.
        offered = (try? container.decode(Bool.self, forKey: .offered)) ?? false
        setupNote = try? container.decodeIfPresent(String.self, forKey: .setupNote)
    }
}

public extension IntegrationOverviewItem {
    /// The two groups of the list.
    enum Group: String, Sendable {
        case source
        case channel
    }

    /// The one status word, as the server decided it.
    enum Status: String, Sendable, CaseIterable {
        case active
        case error
        case off
    }

    /// The row's group; `nil` for a word this build does not know.
    var knownGroup: Group? {
        Group(rawValue: group)
    }

    /// The row's status word; `nil` when not set up or unknown.
    var knownStatus: Status? {
        status.flatMap(Status.init(rawValue:))
    }
}

public extension IntegrationOverview {
    /// The set-up rows of one group, in the server's order.
    func setUp(_ group: IntegrationOverviewItem.Group) -> [IntegrationOverviewItem] {
        items.filter { $0.setUp && $0.knownGroup == group }
    }

    /// What "Add" shows: not set up and offered, nothing else, sources
    /// first because the server sends them first. `apns` is set up by the
    /// app alone and never has an add row, whatever a server sends.
    var addable: [IntegrationOverviewItem] {
        items.filter { !$0.setUp && $0.offered && $0.knownGroup != nil && $0.key != "apns" }
    }

    /// The row of one key.
    func item(_ key: String) -> IntegrationOverviewItem? {
        items.first { $0.key == key }
    }
}
