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
    /// The open ones that stand together with the page (the coach, the
    /// questions about a document), in their column or as a sheet
    /// (``HLBesideHost``). They hold the shell, never the page's layout.
    private(set) var beside: Set<UUID> = []

    var isAnyOpen: Bool {
        !open.isEmpty
    }

    /// Whether a sheet of the page itself is open: a form, a choice, a cover.
    /// It closes with the view that presents it, so a page keeps its parts
    /// until then.
    var isPageSheetOpen: Bool {
        !open.subtracting(beside).isEmpty
    }

    func opened(_ id: UUID, isBeside: Bool = false) {
        open.insert(id)
        if isBeside { beside.insert(id) }
    }

    func closed(_ id: UUID) {
        open.remove(id)
        beside.remove(id)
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

/// Whether a page takes a newly measured size. While one of its sheets is
/// open it keeps the one it has and takes the last measured one afterwards;
/// the first size is always taken.
enum HLPageSizeHold {
    nonisolated static func takes(known: Bool, pageSheetOpen: Bool) -> Bool {
        !known || !pageSheetOpen
    }
}

extension EnvironmentValues {
    /// Set by the shell around its pages; `nil` elsewhere (previews, sheets
    /// of the shell itself, the sign-in flow).
    @Entry var hlSheetPresence: HLSheetPresence?
}
