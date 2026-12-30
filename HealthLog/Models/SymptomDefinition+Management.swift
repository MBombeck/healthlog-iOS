import Foundation

// Adding, renaming, hiding and ordering the person's own symptoms (dev
// #285): `POST /api/symptoms/definitions` and `PATCH`, `DELETE
// /api/symptoms/definitions/{id}`.

/// The icons a symptom may carry: the server's list
/// (`CUSTOM_SYMPTOM_ICON_ALLOWLIST`, the one of the cycle symptoms), so any
/// other name would be refused.
public enum SymptomIcon {
    public static let fallback = "Tag"

    public static let allowList = [
        "Tag", "Activity", "Heart", "HeartPulse", "Brain", "Zap", "Flame", "Snowflake", "Droplet", "CircleDot",
        "BatteryLow", "MoonStar", "PersonStanding", "Drama", "Frown", "Cookie", "Soup", "Pill", "Thermometer", "Stethoscope"
    ]

    /// The same symbols the cycle symptoms show for these names.
    public static func systemImage(_ icon: String?) -> String {
        CycleCustomSymptomDTO.systemImage(forIcon: icon)
    }
}

/// `CreateSymptomDefinitionRequest`.
public struct SymptomDefinitionCreate: Codable, Sendable, Equatable {
    public let label: String
    public let icon: String

    public init(label: String, icon: String) {
        self.label = label
        self.icon = icon
    }
}

/// `UpdateSymptomDefinitionRequest`: only what changed is sent.
public struct SymptomDefinitionPatch: Encodable, Sendable, Equatable {
    public var label: String?
    public var icon: String?
    public var isActive: Bool?
    public var sortOrder: Int?

    public init(label: String? = nil, icon: String? = nil, isActive: Bool? = nil, sortOrder: Int? = nil) {
        self.label = label
        self.icon = icon
        self.isActive = isActive
        self.sortOrder = sortOrder
    }

    public var isEmpty: Bool {
        self == SymptomDefinitionPatch()
    }

    /// The edit between the stored symptom and what the sheet holds. A
    /// symptom without an icon shows the fallback, which is no edit.
    public static func between(_ stored: SymptomDefinition, label: String, icon: String) -> SymptomDefinitionPatch {
        SymptomDefinitionPatch(
            label: label == stored.label ? nil : label,
            icon: icon == (stored.icon ?? SymptomIcon.fallback) ? nil : icon
        )
    }
}

/// The order the person gives the list. Pure.
enum SymptomOrder {
    struct Change: Equatable, Sendable {
        let id: String
        let sortOrder: Int
    }

    /// The writes that move `id` by one place among the shown symptoms: its
    /// place is swapped with the neighbour's. Two with the same place cannot
    /// be told apart by the server, so then the whole list is numbered anew
    /// and only the places that differ are written.
    static func changes(_ shown: [SymptomDefinition], moving id: String, by delta: Int) -> [Change] {
        guard let from = shown.firstIndex(where: { $0.id == id }) else { return [] }
        let to = from + delta
        guard shown.indices.contains(to) else { return [] }
        let places = shown.map(\.sortOrder)
        if zip(places, places.dropFirst()).allSatisfy({ $0 < $1 }) {
            return [
                Change(id: shown[from].id, sortOrder: places[to]),
                Change(id: shown[to].id, sortOrder: places[from])
            ]
        }
        var moved = shown
        moved.swapAt(from, to)
        return moved.enumerated().compactMap { index, definition in
            definition.sortOrder == index ? nil : Change(id: definition.id, sortOrder: index)
        }
    }
}

public extension AccountAccess {
    /// Whether the record on screen lets this person define symptoms: the
    /// server asks MANAGE on the illness section, and the own record always.
    var canManageSymptoms: Bool {
        guard let active else { return true }
        return active.level == .manage && active.allows(section: .illness, write: true)
    }
}
