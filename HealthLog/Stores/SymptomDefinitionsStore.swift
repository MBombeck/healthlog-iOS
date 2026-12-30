import Foundation
import Observation

/// The person's symptom list while it is managed (#285). Built by the
/// screen in its `.task` and gone with it. Like ``MoodTagManagementStore``
/// every write is followed by a fresh read, so the list always shows what the
/// server holds, a half-done reorder included.
@MainActor
@Observable
final class SymptomDefinitionsStore {
    enum State: Equatable {
        case loading
        case loaded
        case disabled(String?)
        case failed
    }

    private(set) var state: State = .loading
    private(set) var definitions: [SymptomDefinition] = []
    private(set) var isMutating = false
    /// The sentence of the last refused write.
    private(set) var mutationError: String?

    @ObservationIgnored private let repository: SymptomEventsRepository
    @ObservationIgnored private let offReason: @MainActor () -> String?

    init(repository: SymptomEventsRepository, offReason: @escaping @MainActor () -> String? = { nil }) {
        self.repository = repository
        self.offReason = offReason
    }

    /// The symptoms offered for logging, in the person's order.
    var shown: [SymptomDefinition] {
        definitions.filter(\.isActive)
    }

    var hidden: [SymptomDefinition] {
        definitions.filter { !$0.isActive }
    }

    func load() async {
        do {
            definitions = try await repository.definitions()
            state = .loaded
        } catch {
            switch EpisodeSymptomsModel.stateAfter(error, offReason: offReason()) {
            case nil: break
            case let .disabled(reason): state = .disabled(reason)
            // A failed read after a write keeps the list on screen.
            default: if state != .loaded { state = .failed }
            }
        }
    }

    /// The error sentence for the sheet, `nil` once it is saved.
    func create(label: String, icon: String) async -> String? {
        await mutate { _ = try await self.repository.createDefinition(SymptomDefinitionCreate(label: label, icon: icon)) }
    }

    func update(_ definition: SymptomDefinition, label: String, icon: String) async -> String? {
        let patch = SymptomDefinitionPatch.between(definition, label: label, icon: icon)
        guard !patch.isEmpty else { return nil }
        return await mutate { try await self.repository.updateDefinition(id: definition.id, patch) }
    }

    func setShown(_ definition: SymptomDefinition, _ isActive: Bool) async {
        mutationError = await mutate {
            try await self.repository.updateDefinition(id: definition.id, SymptomDefinitionPatch(isActive: isActive))
        }
    }

    /// Removes the symptom with everything logged under it.
    func delete(_ definition: SymptomDefinition) async {
        mutationError = await mutate { try await self.repository.deleteDefinition(id: definition.id) }
    }

    func move(_ definition: SymptomDefinition, by delta: Int) async {
        let changes = SymptomOrder.changes(shown, moving: definition.id, by: delta)
        guard !changes.isEmpty else { return }
        mutationError = await mutate {
            for change in changes {
                try await self.repository.updateDefinition(id: change.id, SymptomDefinitionPatch(sortOrder: change.sortOrder))
            }
        }
    }

    private func mutate(_ work: () async throws -> Void) async -> String? {
        guard !isMutating else { return String(localized: "illness.save.failed") }
        isMutating = true
        mutationError = nil
        defer { isMutating = false }
        var sentence: String?
        do {
            try await work()
        } catch {
            sentence = Self.sentence(for: error)
        }
        await load()
        return sentence
    }

    /// What a refused write says.
    nonisolated static func sentence(for error: Error) -> String? {
        if SymptomEventsRepository.isDefinitionLimit(error) {
            return String(localized: "symptoms.manage.limitReached")
        }
        return SymptomEventSheet.message(for: error)
    }
}
