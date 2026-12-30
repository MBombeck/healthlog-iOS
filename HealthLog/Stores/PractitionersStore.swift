import Foundation
import Observation

/// `@MainActor @Observable` store of the record's address book (#279):
/// doctors and practices, by name. Read when the address book or a form that
/// offers it opens, never at launch.
///
/// **PHI.** Who treats a person is part of their record. The store is cleared
/// on sign-out and when another record is selected; an answer that arrives
/// after that is dropped (``generation``).
@MainActor
@Observable
public final class PractitionersStore {
    public private(set) var entries: [PractitionerEntry] = []
    public private(set) var hasLoaded = false
    /// The last read failed and there is nothing to show.
    public private(set) var hasFailed = false

    private let repository: PractitionersRepository
    /// Whether a write may go out; `false` stops it at the demo notice.
    private let writesAllowed: @MainActor () -> Bool
    @ObservationIgnored private var generation = 0

    init(
        repository: PractitionersRepository,
        writesAllowed: @escaping @MainActor () -> Bool = { !DemoNotice.intercept() }
    ) {
        self.repository = repository
        self.writesAllowed = writesAllowed
    }

    public func entry(id: String?) -> PractitionerEntry? {
        guard let id else { return nil }
        return entries.first { $0.id == id }
    }

    /// Reads the list; a failure keeps what is known.
    public func load() async {
        let started = generation
        do {
            let fetched = try await repository.list()
            guard started == generation else { return }
            entries = Self.sorted(fetched)
            hasLoaded = true
            hasFailed = false
        } catch {
            guard started == generation, !(error is CancellationError) else { return }
            HLLog.ui.error("Address book request failed: \(LogSanitizer.redact(String(describing: error)))")
            hasFailed = !hasLoaded
        }
    }

    /// What the form offers while an entry is typed; nothing on a server
    /// without the route.
    func suggestions() async -> PractitionerSuggestions {
        guard ServerFeatureKeys.isOpen(.practitionerSuggestions) else { return .none }
        return await (try? repository.suggestions()) ?? .none
    }

    /// What a save came to: the entry, or what the form says. An empty text
    /// means the demo stopped it.
    enum SaveResult: Equatable {
        case saved(PractitionerEntry)
        case refused(String)
    }

    /// Adds an entry. ``CreateAttempt/filed`` tells whether `body` was filed or
    /// an earlier try whose answer had been lost.
    func create(_ body: PractitionerWrite, attempt: CreateAttempt<PractitionerWrite>) async -> SaveResult {
        await write { repository in
            try await attempt.send(body) { try await repository.create($0, idempotencyKey: $1) }
        }
    }

    /// Changes an entry.
    func update(id: String, _ body: PractitionerWrite) async -> SaveResult {
        await write { try await $0.update(id: id, body) }
    }

    private func write(_ send: (PractitionersRepository) async throws -> PractitionerEntry) async -> SaveResult {
        guard writesAllowed() else { return .refused("") }
        let started = generation
        do {
            let saved = try await send(repository)
            guard started == generation else { return .refused("") }
            entries = Self.sorted(entries.filter { $0.id != saved.id } + [saved])
            return .saved(saved)
        } catch {
            return .refused(sentence(for: error, fallback: "practitioners.saveFailed"))
        }
    }

    /// Removes an entry; the visits keep its name. `nil` when it is gone.
    public func delete(_ entry: PractitionerEntry) async -> String? {
        guard writesAllowed() else { return "" }
        let started = generation
        do {
            try await repository.delete(id: entry.id)
        } catch {
            if case HLError.server(404, _, _) = error {} else {
                return sentence(for: error, fallback: "practitioners.deleteFailed")
            }
        }
        guard started == generation else { return nil }
        entries.removeAll { $0.id == entry.id }
        return nil
    }

    public func clearOnLogout() {
        generation += 1
        entries = []
        hasLoaded = false
        hasFailed = false
    }

    /// Test-only: a list without a request.
    func seedForTesting(_ list: [PractitionerEntry]) {
        entries = Self.sorted(list)
        hasLoaded = true
    }

    private func sentence(for error: Error, fallback: String.LocalizationValue) -> String {
        HLLog.ui.error("Address book write failed: \(LogSanitizer.redact(String(describing: error)))")
        if case let HLError.server(status, _, _) = error, status == 404 || status == 422 || status == 409 {
            return String(localized: status == 404 ? "practitioners.notFound" : fallback)
        }
        return HLError.userFacingText(for: error)
    }

    nonisolated static func sorted(_ list: [PractitionerEntry]) -> [PractitionerEntry] {
        list.sorted { lhs, rhs in
            let order = (lhs.name ?? "").localizedStandardCompare(rhs.name ?? "")
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }
}

extension PractitionersStore: LogoutClearable {}
