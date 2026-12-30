@testable import HealthLog
import SwiftUI
import Testing

/// #262: every page that lists who has access shows the same states.
@Suite("HLAccessList — states (#262)")
struct HLAccessListTests {
    private typealias List = HLAccessList<HLStatCell, HLAccessRow>

    @Test("The first read shows placeholders, an answer without entries the one line")
    func firstRead() {
        #expect(List.phase(isEmpty: true, isLoading: true) == .loading)
        #expect(List.phase(isEmpty: true, isLoading: false) == .empty)
    }

    @Test("Known rows stay visible through a reload")
    func reload() {
        #expect(List.phase(isEmpty: false, isLoading: true) == .rows)
        #expect(List.phase(isEmpty: false, isLoading: false) == .rows)
    }
}

/// The row itself: one question and one deletion whichever way it is asked,
/// and the whole width for the name.
@Suite("HLAccessRow — one runner, full width")
@MainActor
struct HLAccessRowTests {
    /// Holds a deletion open until the test lets it go.
    @MainActor
    private final class Gate {
        var runs = 0
        var isOpen = false

        func pass() async {
            runs += 1
            while !isOpen {
                await Task.yield()
            }
        }
    }

    @Test("The sign asks through the runner of its row, a button on its own through its own")
    func signUsesTheRowsRunner() {
        let runner = HLDeleteRunner()
        let action = HLDeleteAction.confirmed(title: "Revoke this token?") {}
        #expect(HLDeleteButton(form: .icon, action: action, runner: runner).activeRunner === runner)
        #expect(HLDeleteButton(form: .icon, action: action).activeRunner !== runner)
    }

    @Test("While one way ends the access, no other way asks or ends it again")
    func oneDeletionAtATime() async {
        let gate = Gate()
        let runner = HLDeleteRunner()
        let action = SettingsRevokeAction.passkey { await gate.pass() }
        runner.trigger(action)
        runner.confirm()
        #expect(HLAccessRow.isEnding(isRevoking: false, isRunning: runner.isRunning))

        // The pull, the menu and the sign all end here.
        runner.trigger(action)
        #expect(!runner.isAsking, "no second question while the first answer is carried out")
        runner.confirm()

        gate.isOpen = true
        for _ in 0 ..< 1000 where runner.isRunning {
            await Task.yield()
        }
        #expect(gate.runs == 1)
        #expect(!HLAccessRow.isEnding(isRevoking: false, isRunning: runner.isRunning))
        #expect(HLAccessRow.isEnding(isRevoking: true, isRunning: false), "a store that knows says so")
    }

    @Test("The touch that ends a pull on the row is no tap on the sign")
    func pullIsNoTap() {
        let runner = HLDeleteRunner()
        let action = HLDeleteAction.confirmed(title: "Revoke this token?") {}
        runner.trigger(action, endsSwipe: true)
        #expect(!runner.isAsking)
        runner.trigger(action)
        #expect(runner.isAsking)
    }

    /// 256 pt: the inside of a card in a 320 pt window.
    @Test("A state takes a line of its own and no width from name and facts", arguments: [DynamicTypeSize.large, .xxxLarge])
    func stateTakesNoWidth(typeSize: DynamicTypeSize) throws {
        func height(status: HLRowStatus?) throws -> CGFloat {
            let row = HLAccessRow(
                title: Text(verbatim: "Помощник ChatGPT"),
                detail: Text(verbatim: "health:read, health:write, 12.11.2026"),
                status: status,
                identifier: "test",
                revoke: .confirmed(title: "Revoke this token?") {}
            )
            return try DesignContractMeasure.size(of: row, width: 256, typeSize: typeSize).height
        }
        let status = HLRowStatus("Может также записывать", icon: "square.and.pencil", tone: .warning)
        let badge = try DesignContractMeasure.size(of: status.badge, width: 180, typeSize: typeSize).height
        let plain = try height(status: nil)
        let withStatus = try height(status: status)
        #expect(withStatus > plain, "the state stands under the facts")
        #expect(withStatus <= plain + badge + HLSpace.sm, "name and facts keep their lines: \(plain) and \(withStatus), state \(badge)")
    }
}

/// A row that stacks gives its text the whole width; the glyph slot of the
/// side-by-side form must not take half of it.
@Suite("HLRowLayout — stacked rows keep the text's width")
@MainActor
struct HLRowLayoutStackedWidthTests {
    @Test("A stacked row without a glyph is no taller than its text at the same width", arguments: [
        DynamicTypeSize.accessibility1, .accessibility3
    ])
    func stackedTextKeepsTheWidth(typeSize: DynamicTypeSize) throws {
        let title = "Blutdruck am Morgen und am Abend vor dem Essen"
        let row = HLRowLayout(title: Text(verbatim: title))
        let text = HLRowTitle(Text(verbatim: title)).frame(maxWidth: .infinity, alignment: .leading)
        let rowHeight = try DesignContractMeasure.size(of: row, typeSize: typeSize).height
        let textHeight = try DesignContractMeasure.size(of: text, typeSize: typeSize).height
        // An empty trailing slot may keep its gap.
        #expect(rowHeight <= textHeight + HLSpace.sm, "row \(rowHeight), text \(textHeight)")
    }
}
