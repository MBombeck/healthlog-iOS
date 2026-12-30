import Foundation
import Observation

/// The emergency profile of the record on screen. Built by the card in its
/// `.task` and gone with it (like ``AnamnesisFactsStore``), so no answer
/// survives a change of person.
@MainActor
@Observable
public final class EmergencyProfileStore {
    public enum State: Equatable {
        case loading
        /// The server has no profile for this person: no card.
        case unavailable
        case failed
        case loaded(EmergencyProfile)
    }

    public private(set) var state: State = .loading
    /// What the sheet says after a refused save.
    public private(set) var saveError: String?

    @ObservationIgnored private let repository: EmergencyProfileRepository
    /// Runs after a save that changed something: the Wallet card reads again.
    @ObservationIgnored private let onChanged: @MainActor () -> Void

    public init(repository: EmergencyProfileRepository, onChanged: @escaping @MainActor () -> Void = {}) {
        self.repository = repository
        self.onChanged = onChanged
    }

    public var profile: EmergencyProfile? {
        if case let .loaded(profile) = state { return profile }
        return nil
    }

    /// Reads the profile. A failed read keeps what is already shown.
    public func load() async {
        do {
            state = try await .loaded(repository.profile())
        } catch {
            if EmergencyProfileRepository.isUnavailable(error) {
                state = .unavailable
            } else if profile == nil, !Self.isCancelled(error) {
                state = .failed
            }
        }
    }

    /// `true` when the sheet may close.
    public func save(_ draft: EmergencyProfileDraft) async -> Bool {
        guard let profile else { return false }
        saveError = nil
        let patch = draft.patch(from: profile)
        guard !patch.isEmpty else { return true }
        do {
            state = try await .loaded(repository.update(patch))
        } catch {
            let text = (error as? HLError)?.userFacingDescription ?? ""
            saveError = text.isEmpty ? String(localized: "emergencyProfile.saveError") : text
            return false
        }
        onChanged()
        return true
    }

    public func clearSaveError() {
        saveError = nil
    }

    private static func isCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if case .canceled? = error as? HLError { return true }
        return false
    }
}
