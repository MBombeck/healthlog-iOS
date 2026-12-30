import Foundation
@testable import HealthLog
import Testing
import TipKit

/// #326: the hints on Home and what brings them.
@Suite("Feature tips: triggers and row (#326)", .serialized)
@MainActor
struct FeatureTipsTests {
    /// The app's TipKit store is open before any test runs (Spezi opens it)
    /// and lasts between runs, so the hints count and close under names of
    /// this run. One test walks the whole way: nothing before the count is
    /// reached, the hint at it, gone after closing, and the other one waits
    /// its week.
    @Test("A hint comes with its count, goes for good when closed, and holds the other one back for a week")
    func triggers() async throws {
        try? Tips.configure()
        let run = UUID().uuidString
        let taken = Tips.Event(id: "taken.\(run)")
        let entered = Tips.Event(id: "entered.\(run)")
        let closed = Tips.Event(id: "closed.\(run)")
        let dose = DoseControlTip(id: "dose.\(run)", counted: taken, closed: closed)
        let pressure = BloodPressureWidgetTip(id: "pressure.\(run)", counted: entered, closed: closed)

        for _ in 0 ..< 4 {
            await taken.donate()
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!dose.shouldDisplay)

        await taken.donate()
        #expect(await Self.becomes(true, dose))
        #expect(!pressure.shouldDisplay)

        dose.invalidate(reason: .tipClosed)
        await closed.donate()
        #expect(await Self.becomes(false, dose))

        for _ in 0 ..< 10 {
            await entered.donate()
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!pressure.shouldDisplay)
    }

    @Test("The hints of the app count what the app reports")
    func wiring() {
        #expect(DoseControlTip().counted.id == DoseControlTip.taken.id)
        #expect(BloodPressureWidgetTip().counted.id == BloodPressureWidgetTip.entered.id)
        #expect(DoseControlTip().closed.id == FeatureTips.closed.id)
        #expect(BloodPressureWidgetTip().closed.id == FeatureTips.closed.id)
    }

    @Test("Each hint is one row with a title, a line and one labelled button")
    func rows() throws {
        for tip in [DoseControlTip(), BloodPressureWidgetTip()] as [any FeatureTip] {
            let ask = tip.ask
            #expect(!ask.title.isEmpty && !ask.title.hasPrefix("tip."))
            #expect(ask.body?.isEmpty == false && ask.body?.hasPrefix("tip.") == false)
            #expect(ask.actions.count == 1)
            #expect(try TodayAsksPresentation.label(#require(ask.primaryAction)) == TodayHeroCopy.actionLabel("daily.action.ok"))
            #expect(ask.secondaryAction == nil)
            #expect(!TodayAsksPresentation.isSafety(ask))
        }
        #expect(DoseControlTip().ask.itemKey != BloodPressureWidgetTip().ask.itemKey)
    }

    @Test("Only a dose that was taken and landed counts")
    func countedDoses() {
        #expect(FeatureTips.countsAsDoseByHand(.taken, outcome: .success))
        #expect(FeatureTips.countsAsDoseByHand(.taken, outcome: .queued))
        #expect(!FeatureTips.countsAsDoseByHand(.skipped, outcome: .success))
        #expect(!FeatureTips.countsAsDoseByHand(.snoozed, outcome: .success))
        #expect(!FeatureTips.countsAsDoseByHand(.taken, outcome: .failed(.canceled)))
    }

    private static func becomes(_ expected: Bool, _ tip: any Tip) async -> Bool {
        for _ in 0 ..< 50 {
            if tip.shouldDisplay == expected { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}
