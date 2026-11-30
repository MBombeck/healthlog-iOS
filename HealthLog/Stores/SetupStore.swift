import Foundation
import Observation

/// The resolved setup state behind the "Finish setting up" card (server
/// 1.50.0, #203, feature key `setup.resolved-state`).
///
/// The server decides whether the card shows, which rows it lists and what
/// each says; hiding the card is a write to the server, so it holds on every
/// device. Without the key the store is inert: nothing is asked, no card.
@MainActor
@Observable
final class SetupStore {
    /// Why hiding the card did not go through.
    enum DismissFailure: Equatable, Sendable {
        /// 403 `setup.demo`: a demo server's shared account writes nothing.
        case demo
        case failed
    }

    private(set) var state: SetupState?
    private(set) var isDismissing = false
    /// The last refused hide, until the next attempt or read.
    private(set) var dismissFailure: DismissFailure?
    /// Set when a row led away, so the state is read again on return.
    @ObservationIgnored private var openedTask = false
    @ObservationIgnored private let transport: SetupTransport
    @ObservationIgnored private let isOpen: @MainActor () -> Bool

    init(transport: SetupTransport, isOpen: @escaping @MainActor () -> Bool = { SetupFeature.isOpen() }) {
        self.transport = transport
        self.isOpen = isOpen
    }

    /// Whether the server resolves the setup state at all.
    var isAvailable: Bool {
        isOpen()
    }

    /// The person half while the server says the card shows; `nil` otherwise.
    var card: SetupState.Person? {
        guard isOpen(), let person = state?.person, person.cardShown else { return nil }
        return person
    }

    /// Whether the account has hidden the card, so Settings offers to show
    /// it again. Showing it again only lifts the hide: the card appears
    /// while the server's other conditions hold.
    var canShowCardAgain: Bool {
        isOpen() && state?.person.cardDismissed == true
    }

    /// Reads the state. A failed read keeps what was shown.
    func refresh() async {
        guard isOpen() else {
            state = nil
            return
        }
        guard let fresh = try? await transport.state() else { return }
        state = fresh
        dismissFailure = nil
    }

    /// A row led away: its task may be done on return.
    func noteTaskOpened() {
        openedTask = true
    }

    func refreshIfTaskWasOpened() async {
        guard openedTask else { return }
        openedTask = false
        await refresh()
    }

    /// Hides the card for the account (or shows it again). The card follows
    /// the server's answer; a refusal leaves it standing and says why.
    @discardableResult
    func setCardDismissed(_ dismissed: Bool) async -> Bool {
        guard isOpen(), !isDismissing else { return false }
        isDismissing = true
        dismissFailure = nil
        defer { isDismissing = false }
        do {
            state = try await transport.setCardDismissed(dismissed)
            return true
        } catch {
            dismissFailure = Self.dismissFailure(for: error)
            return false
        }
    }

    func clearOnLogout() {
        state = nil
        dismissFailure = nil
        openedTask = false
    }

    nonisolated static let demoErrorCode = "setup.demo"

    nonisolated static func dismissFailure(for error: Error) -> DismissFailure {
        switch error as? HLError {
        case let .server(status, code, _) where status == 403 && code == demoErrorCode: .demo
        case let .refusedWithReason(code, _) where code == demoErrorCode: .demo
        default: .failed
        }
    }
}
