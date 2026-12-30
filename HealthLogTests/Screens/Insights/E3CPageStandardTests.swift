import SwiftUI
import Testing

#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// The detail pages of Insights, charts and custom metrics in the app's one
/// form: the period choice in the floating bar at the bottom edge, the bar
/// actions in their fixed places. Pure value checks, no view.
@Suite("E3-C — period choice, page actions")
@MainActor
struct E3CPageStandardTests {
    @Test("the floating period capsule is narrow and becomes a menu from the first accessibility size")
    func floatingPeriodForm() {
        #expect(HLFloatingPeriodControl<MoodPeriod>.maxWidth <= 320)
        #expect(!HLFloatingPeriodControl<MoodPeriod>.usesMenu(at: .xxxLarge))
        #expect(HLFloatingPeriodControl<ChartDetailStore.Range>.usesMenu(at: .accessibility1))
    }

    @Test("every period choice of the area is the shared picker: segments, a menu from the first accessibility size")
    func periodChoiceForm() {
        #expect(!HLPeriodPicker<MoodPeriod>.usesMenu(at: .xxxLarge))
        #expect(HLPeriodPicker<MoodPeriod>.usesMenu(at: .accessibility1))
        #expect(!HLPeriodPicker<CustomMetricSeries.Range>.usesMenu(at: .large))
        #expect(HLPeriodPicker<ChartDetailStore.Range>.usesMenu(at: .accessibility5))
        #expect(HLPeriodPicker<ChartDetailStore.Range>.identifier == "hl.periodPicker")
    }

    @Test("a custom metric logs a value with the plus at the edge and edits its definition under More")
    func customMetricActions() {
        let actions = CustomMetricDetailScreen.pageActions(metric: Self.metric(), editDefinition: {}, logValue: {})
        #expect(actions.items.map(\.role) == [.more, .add])
        #expect(actions.items.map(\.systemImage) == ["ellipsis", "plus"])
        #expect(actions.items.map(\.identifier) == ["customMetric.detail.more", "customMetric.detail.add"])
        #expect(!actions.items.contains { $0.systemImage == "slider.horizontal.3" })
    }

    private static func metric(description: String? = nil) -> CustomMetricDTO {
        CustomMetricDTO(id: "cm-1", name: "Griffkraft", unit: "kg", description: description)
    }

    @Test("a custom metric's own description stands behind the (i), and without one there is no (i) (#251)")
    func customMetricDescription() {
        let actions = CustomMetricDetailScreen.pageActions(
            metric: Self.metric(description: "Mit der rechten Hand"), editDefinition: {}, logValue: {}
        )
        #expect(actions.items.map(\.role) == [.info, .more, .add])
        guard case let .info(content)? = actions.items.first?.kind else {
            Issue.record("no info")
            return
        }
        #expect(content.about == "Mit der rechten Hand")
        #expect(!content.isMedical)
        // All three stay symbols: nothing folds into a second "More".
        #expect(HLTabHeaderActions.arrangement(of: actions.items.map(\.role)).folded.isEmpty)
    }

    @Test("the course of an own metric and of a lab marker opens from the bar, between setting and more (#267)")
    func fullScreenFromTheBar() {
        var isOpen = false
        let binding = Binding(get: { isOpen }, set: { isOpen = $0 })
        let own = CustomMetricDetailScreen.pageActions(
            metric: Self.metric(description: "Mit der rechten Hand"), fullscreen: binding, editDefinition: {}, logValue: {}
        )
        #expect(own.items.map(\.role) == [.info, .fullScreen, .more, .add])
        guard case let .button(open)? = own.items.first(where: { $0.role == .fullScreen })?.kind else {
            Issue.record("no way to the whole screen")
            return
        }
        open()
        #expect(isOpen)
        let lab = BiomarkerDetailScreen.markerActions(marker: nil, analyte: "LDL", sheet: .constant(nil), fullscreen: binding)
        #expect(lab.map(\.role) == [.info, .fullScreen])
    }

    @Test("the other series pages explain themselves behind the (i), with their references (#251)")
    func seriesPagesExplain() {
        for info in [NutrientDetailScreen.info(for: .magnesium), InsightsSpecialPageInfo.sleepStages(), InsightsSpecialPageInfo.ecg()] {
            #expect(!info.isEmpty, "\(info.identifier)")
            #expect(!info.references.isEmpty, "\(info.identifier)")
        }
    }

    @Test("a custom metric that is not loaded has no bar actions")
    func customMetricWithoutMetric() {
        let actions = CustomMetricDetailScreen.pageActions(metric: nil, editDefinition: {}, logValue: {})
        #expect(actions.items.isEmpty)
    }

    @Test("the plus runs the log action, not the editor")
    func customMetricPlusLogsAValue() {
        var logged = 0
        var edited = 0
        let actions = CustomMetricDetailScreen.pageActions(
            metric: Self.metric(),
            editDefinition: { edited += 1 },
            logValue: { logged += 1 }
        )
        guard let add = actions.items.first(where: { $0.role == .add }), case let .button(run) = add.kind else {
            Issue.record("no add button")
            return
        }
        run()
        #expect(logged == 1)
        #expect(edited == 0)
    }
}
