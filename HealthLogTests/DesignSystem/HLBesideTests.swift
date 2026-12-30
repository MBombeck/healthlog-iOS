@testable import HealthLog
import SwiftUI
import Testing

/// What stands beside the page (#359): where it does, and that one thing
/// stands there at a time and its page hears of the close once.
@Suite("HLBeside")
@MainActor
struct HLBesideTests {
    private let page = UUID()
    private let otherPage = UUID()

    @Test("beside only in the regular shell, never from inside a sheet")
    func rule() {
        #expect(HLBesideRule.standsBeside(hasHost: true, inSheet: false))
        #expect(!HLBesideRule.standsBeside(hasHost: false, inSheet: false))
        #expect(!HLBesideRule.standsBeside(hasHost: true, inSheet: true))
    }

    @Test("a page too narrow for both keeps the sheet")
    func room() {
        #expect(!HLBesideRule.hasRoom(width: 669))
        #expect(!HLBesideRule.hasRoom(width: 951))
        // An 11-inch iPad across with its sidebar.
        #expect(!HLBesideRule.hasRoom(width: 1180 - HLLayout.sidebarWidth.ideal))
        // A 13-inch iPad: across beside the sidebar, and upright without it.
        #expect(HLBesideRule.hasRoom(width: 1376 - HLLayout.sidebarWidth.ideal))
        #expect(HLBesideRule.hasRoom(width: 1032))
    }

    @Test("wherever the column stands, the list keeps its detail beside it: the questions never push out their document")
    func documentStays() {
        for width in stride(from: CGFloat(600), through: 1400, by: 1) where HLBesideRule.hasRoom(width: width) {
            let page = width - HLBesideColumn.width
            for kind in [HLListDetailKind.rows, .navigation] {
                #expect(
                    HLListDetailLayout.resolve(width: page, typeSize: .large, kind: kind).isSideBySide,
                    "\(kind) at \(width)"
                )
            }
        }
    }

    @Test("a close tells the page once")
    func closesOnce() {
        let host = HLBesideHost()
        var closed = 0
        host.show(id: "a", owner: page, content: AnyView(EmptyView())) { closed += 1 }
        #expect(host.isOpen)
        host.close()
        host.close()
        host.close(id: "a", notifies: true)
        #expect(!host.isOpen)
        #expect(closed == 1)
    }

    @Test("another page's thing replaces the one before, whose page hears of it")
    func replaces() {
        let host = HLBesideHost()
        var closed: [String] = []
        host.show(id: "a", owner: page, content: AnyView(EmptyView())) { closed.append("a") }
        host.show(id: "b", owner: otherPage, content: AnyView(EmptyView())) { closed.append("b") }
        #expect(host.isOpen)
        #expect(host.entry?.id == "b")
        #expect(closed == ["a"])
        // The first page's late close leaves the second alone.
        host.close(id: "a", notifies: true)
        host.close(owner: page)
        #expect(host.isOpen)
    }

    @Test("the coach asked again on the same page stays open and takes the new question")
    func asksAgain() {
        let host = HLBesideHost()
        var closed = 0
        host.show(id: "first", owner: page, viewID: "coach", content: AnyView(EmptyView())) { closed += 1 }
        host.show(id: "second", owner: page, viewID: "coach", content: AnyView(EmptyView())) { closed += 1 }
        #expect(host.isOpen)
        #expect(host.entry?.id == "second")
        #expect(host.entry?.viewID == "coach", "one view, so what it holds stays")
        #expect(closed == 0)
        // The cross then closes it for the page.
        host.close()
        #expect(closed == 1)
    }

    @Test("the coach asked from another page is the same coach, and the first page lets go")
    func asksFromAnotherPage() {
        let host = HLBesideHost()
        var closed = 0
        host.show(id: "first", owner: page, viewID: "coach", content: AnyView(EmptyView())) { closed += 1 }
        host.show(id: "second", owner: otherPage, viewID: "coach", content: AnyView(EmptyView())) {}
        #expect(host.shows(viewID: "coach"))
        #expect(closed == 1)
    }

    @Test("a window that gets narrow moves the content into a sheet and does not end it")
    func movesToSheet() {
        let host = HLBesideHost()
        var closed = 0
        host.hasRoom = true
        host.show(id: "a", owner: page, content: AnyView(EmptyView())) { closed += 1 }
        #expect(host.showsColumn)
        host.hasRoom = false
        #expect(!host.showsColumn)
        // What disappears from the column asks this before it ends its answer.
        #expect(host.shows(viewID: "a"))
        #expect(closed == 0)
        host.close()
        #expect(!host.shows(viewID: "a"))
        #expect(closed == 1)
    }

    @Test("a page out of sight takes along what is about it, without giving it up")
    func goesWithThePage() {
        let host = HLBesideHost()
        var closed = 0
        host.show(id: "a", owner: page, content: AnyView(EmptyView())) { closed += 1 }
        host.close(owner: page)
        #expect(!host.isOpen)
        #expect(closed == 0, "the page keeps its item and shows it again when it comes back")
    }

    @Test("what stands beside holds the shell, a form of the page also its layout")
    func presence() {
        let presence = HLSheetPresence()
        let coach = UUID()
        let form = UUID()
        presence.opened(coach, isBeside: true)
        #expect(presence.isAnyOpen)
        #expect(!presence.isPageSheetOpen)
        presence.opened(form)
        #expect(presence.isPageSheetOpen)
        presence.closed(form)
        #expect(!presence.isPageSheetOpen)
        presence.closed(coach)
        #expect(!presence.isAnyOpen)
    }

    @Test("a dropped file that was refused is explained at once unless a sheet is in the way")
    func refusedDrop() {
        #expect(DocumentPageSheet.leavesPageFree(nil, showsColumn: false))
        #expect(DocumentPageSheet.leavesPageFree(.chat, showsColumn: true))
        #expect(!DocumentPageSheet.leavesPageFree(.chat, showsColumn: false))
        #expect(!DocumentPageSheet.leavesPageFree(.conditions, showsColumn: true))
    }

    @Test("the column is one module at least")
    func width() {
        #expect(HLBesideColumn.width >= HLLayout.module)
    }
}

/// What a half-typed question to the coach goes through while the window and
/// the page change under it (#359).
@Suite("Coach composer")
struct CoachComposerTests {
    private func offer(_ seed: String?, _ launch: UUID, to composer: inout CoachComposer) -> Bool {
        composer.offer(seed, launch: launch)
    }

    @Test("the opener of a page fills an empty field once, however often the view is built")
    func opener() {
        var composer = CoachComposer()
        let launch = UUID()
        #expect(offer(" What does my weight tell me? ", launch, to: &composer) == true)
        #expect(composer.text == "What does my weight tell me?")
        composer.text = ""
        // The same tap in the other form of the coach.
        #expect(offer("What does my weight tell me?", launch, to: &composer) == false)
        #expect(composer.text.isEmpty)
    }

    @Test("a card that asks the open coach replaces an opener nobody touched")
    func nextOpener() {
        var composer = CoachComposer()
        composer.offer("First", launch: UUID())
        #expect(offer("Second", UUID(), to: &composer) == true)
        #expect(composer.text == "Second")
        // The plain coach button brings no opener and takes the old one back.
        #expect(offer(nil, UUID(), to: &composer) == false)
        #expect(composer.text.isEmpty)
    }

    @Test("words of the person stay")
    func typed() {
        var composer = CoachComposer()
        composer.offer("First", launch: UUID())
        composer.text = "First, and why?"
        #expect(offer("Second", UUID(), to: &composer) == false)
        #expect(composer.text == "First, and why?")
        composer.clear()
        #expect(composer == CoachComposer())
    }
}
