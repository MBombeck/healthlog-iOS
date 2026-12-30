import Foundation
import Observation

/// What the category row of the add and the edit form stands on: a built-in
/// category, one of the person's own, one this build does not know, or a new
/// one still to be named.
struct MedicationCategoryPick: Hashable {
    /// The value a medication carries (`VITAMIN`, `custom:<uuid>`).
    let wire: String
    /// The row's word, `nil` for a built-in category (from the catalogue).
    private let label: String?

    static let other = MedicationCategoryPick(.other)
    /// "Neue Kategorie": the name is asked for under the row.
    static let new = MedicationCategoryPick(wire: "", label: nil)

    init(_ option: MedicationCategoryOption) {
        self.init(wire: option.wireValue, label: nil)
    }

    init(_ category: MedicationCustomCategory) {
        self.init(wire: category.key, label: category.label)
    }

    init(wire: String, label: String?) {
        self.wire = wire
        self.label = label
    }

    /// The category as the medication has it.
    init(_ state: EditMedicationFormState, stored: String?) {
        if let option = state.category {
            self.init(option)
        } else {
            self.init(wire: stored ?? MedicationCategoryOption.other.wireValue, label: state.unknownCategoryLabel)
        }
    }

    var builtIn: MedicationCategoryOption? {
        MedicationCategoryOption(rawValue: wire)
    }

    var displayName: String {
        if self == .new { return String(localized: "medications.category.new") }
        return builtIn?.displayName ?? label ?? MedicationCard.localizedCategory(wire, label: nil)
    }

    /// The same category, whatever word it was read with.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wire == rhs.wire
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(wire)
    }

    /// The choice, top to bottom: the built-in ones, the person's own that are
    /// not hidden, the way to a new one. A category the medication already has
    /// always stands in it, also a hidden one or one this build cannot name:
    /// opening the form never changes it.
    ///
    /// - Parameter own: `nil` until the server answered (or for one without
    ///   own categories): then none is offered, and no new one.
    static func options(own: [MedicationCustomCategory]?, current: Self) -> [Self] {
        var options = MedicationCategoryOption.allCases.map { Self($0) }
        options += (own ?? []).filter(\.isActive).map { Self($0) }
        if current != .new, !options.contains(current) { options.append(current) }
        if own != nil { options.append(.new) }
        return options
    }

    /// The name to add, trimmed and within the server's limit; `nil` for none.
    static func name(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= MedicationsRepository.categoryLabelLimit else { return nil }
        return trimmed
    }
}

/// The person's own categories while a form is open, and the one being added.
@MainActor
@Observable
final class MedicationCategoriesModel {
    /// `nil` until read, and with a server that has none.
    private(set) var own: [MedicationCustomCategory]?
    /// The name typed for ``MedicationCategoryPick/new``.
    var newName = ""

    func load(_ repo: MedicationsRepository?) async {
        guard own == nil, let repo else { return }
        own = try? await repo.customCategories()
    }

    /// Whether the form may be saved with this choice.
    func isValid(_ pick: MedicationCategoryPick) -> Bool {
        pick != .new || MedicationCategoryPick.name(newName) != nil
    }

    /// The category to save: a new one is added on the server first. A name
    /// the person already uses takes that category instead of a second one,
    /// also a hidden one. Throws the server's refusal.
    func resolve(_ pick: MedicationCategoryPick, repo: MedicationsRepository?) async throws -> MedicationCategoryPick {
        guard pick == .new, let name = MedicationCategoryPick.name(newName) else { return pick }
        if let known = own?.first(where: { $0.label.compare(name, options: .caseInsensitive) == .orderedSame }) {
            return MedicationCategoryPick(known)
        }
        guard let repo else { throw HLError.notPersisted("category") }
        let created = try await repo.createCategory(label: name)
        own = (own ?? []) + [created]
        return MedicationCategoryPick(created)
    }

    /// The error under the form when the new category did not get through.
    /// Nothing is queued here, so a lost connection says "not saved" and not
    /// "we'll retry".
    nonisolated static func shown(_ error: any Error) -> HLError {
        guard let error = error as? HLError else { return .notPersisted("category") }
        switch error {
        case let .server(status, code, _) where code == MedicationsRepository.categoryLimitReachedCode:
            return .server(status: status, code: code, message: String(localized: "medications.category.limitReached"))
        case .network, .offline, .idempotencyReplayInFlight:
            return .notPersisted("category")
        default:
            return error
        }
    }
}
