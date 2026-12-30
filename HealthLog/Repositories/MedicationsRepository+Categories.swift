import Foundation

/// One of the person's own medication categories (server v1.40, #1041).
public struct MedicationCustomCategory: Codable, Sendable, Hashable, Identifiable {
    /// `custom:<uuid>`, what a medication's `category` carries.
    public let key: String
    /// The person's own words.
    public let label: String
    /// `false`: hidden from the choice, still shown on its medications.
    public let isActive: Bool

    public var id: String {
        key
    }

    public init(key: String, label: String, isActive: Bool = true) {
        self.key = key
        self.label = label
        self.isActive = isActive
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        label = try container.decode(String.self, forKey: .label)
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
    }
}

/// **`/api/medications/categories`** (#283).
///
/// `GET` lists the record's own categories in the order of the web's choice,
/// hidden ones included; `POST { label }` adds one and answers with its key.
/// Both are plain, interactive calls: nothing is queued, because a medication
/// can only name a key the server has already given out.
public extension MedicationsRepository {
    /// The server takes at most this many characters.
    static let categoryLabelLimit = 40
    /// The code of a 21st category.
    static let categoryLimitReachedCode = "medications.category.limitReached"

    private struct CategoryList: Codable {
        let categories: [MedicationCustomCategory]
    }

    private struct NewCategory: Codable {
        let label: String
    }

    func customCategories() async throws -> [MedicationCustomCategory] {
        let request: APIRequest<CategoryList> = .get("/api/medications/categories")
        return try await api.send(request).categories
    }

    func createCategory(label: String) async throws -> MedicationCustomCategory {
        let request: APIRequest<MedicationCustomCategory> = try .post(
            "/api/medications/categories",
            body: NewCategory(label: label),
            idempotencyKey: IdempotencyKey()
        )
        return try await api.send(request)
    }
}
