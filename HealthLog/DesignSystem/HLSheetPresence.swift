import Observation
import SwiftUI

/// Z6 — which form sheets of the shell's pages are open. The shell builds a
/// tab bar or a sidebar depending on the window's size class, and the two
/// have their own identity: switching tears the pages down and with them a
/// sheet and what was typed into it. While one is open the shell keeps the
/// layout it has (``HLShellSizeClassHold``) and switches once it closes.
@MainActor
@Observable
final class HLSheetPresence {
    private(set) var open: Set<UUID> = []

    var isAnyOpen: Bool {
        !open.isEmpty
    }

    func opened(_ id: UUID) {
        open.insert(id)
    }

    func closed(_ id: UUID) {
        open.remove(id)
    }
}

/// The size class the shell builds for while page sheets are open: the one
/// it already has. Unknown before the first build, then the live one.
enum HLShellSizeClassHold {
    nonisolated static func resolve(
        live: UserInterfaceSizeClass?,
        built: UserInterfaceSizeClass?,
        sheetsOpen: Bool
    ) -> UserInterfaceSizeClass? {
        guard sheetsOpen, let built else { return live }
        return built
    }
}

extension EnvironmentValues {
    /// Set by the shell around its pages; `nil` elsewhere (previews, sheets
    /// of the shell itself, the sign-in flow).
    @Entry var hlSheetPresence: HLSheetPresence?
}
