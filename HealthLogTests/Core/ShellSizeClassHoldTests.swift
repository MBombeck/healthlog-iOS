@testable import HealthLog
import SwiftUI
import Testing

/// Z6 — a window that changes its size class while a page's form sheet is
/// open keeps its shell until the sheet closes, so the sheet and its input
/// stay.
@MainActor
@Suite("Shell size class hold")
struct ShellSizeClassHoldTests {
    @Test("An open page sheet holds the built class, a closed one lets the live class through")
    func holdWhileSheetOpen() {
        #expect(HLShellSizeClassHold.resolve(live: .compact, built: .regular, sheetsOpen: true) == .regular)
        #expect(HLShellSizeClassHold.resolve(live: .regular, built: .compact, sheetsOpen: true) == .compact)
        #expect(HLShellSizeClassHold.resolve(live: .compact, built: .regular, sheetsOpen: false) == .compact)
        // Nothing built yet: the live class.
        #expect(HLShellSizeClassHold.resolve(live: .regular, built: nil, sheetsOpen: true) == .regular)
    }

    @Test("The presence counts each sheet once and empties when the last one closes")
    func presenceTracksSheets() {
        let presence = HLSheetPresence()
        let first = UUID()
        let second = UUID()
        presence.opened(first)
        presence.opened(first)
        presence.opened(second)
        #expect(presence.isAnyOpen)
        presence.closed(first)
        #expect(presence.isAnyOpen)
        presence.closed(second)
        #expect(!presence.isAnyOpen)
    }

    @Test("a page keeps its columns while a form or a chart of it is open, and takes its first size always")
    func pageHoldsItsSize() {
        #expect(HLPageSizeHold.takes(known: false, pageSheetOpen: true))
        #expect(HLPageSizeHold.takes(known: true, pageSheetOpen: false))
        #expect(!HLPageSizeHold.takes(known: true, pageSheetOpen: true))
    }
}
