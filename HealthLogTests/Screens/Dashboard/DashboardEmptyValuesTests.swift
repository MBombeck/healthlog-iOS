import Foundation
@testable import HealthLog
import Testing

/// Home's metrics without a value stand in one line at the end of the grid on
/// a wide page instead of as tiles with a dash (#344).
@Suite("Home's empty values line")
struct DashboardEmptyValuesTests {
    private func slot(_ kind: MetricKind, latest: Double? = nil) -> DashboardPulseTileSource.Slot {
        DashboardPulseTileSource.Slot(
            layoutKind: kind,
            metric: DashboardMetric(
                id: kind.rawValue, kind: kind, title: kind.rawValue, latestValue: latest, secondaryValue: nil,
                unit: "", trend: .unknown, sparkline: [], updatedAt: nil
            )
        )
    }

    private let states: [MetricKind: MetricDataState] = [
        .bodyFat: .empty(reason: .noData),
        .vo2Max: .empty(reason: .outsideRange(latestAt: Date(timeIntervalSince1970: 0))),
        .weight: .loading,
        .steps: .empty(reason: .noData)
    ]

    @Test("the line stands from two modules on, never on a phone", arguments: [
        (320.0, false), (370, false), (440, false), (508, false), (615, false),
        (616, true), (637, true), (712, true), (919, true), (1024, true), (1248, true)
    ])
    func width(width: Double, stands: Bool) {
        #expect(HLEmptyValuesRow.stands(contentWidth: width) == stands)
    }

    @Test("only a settled, empty metric counts as empty")
    func settled() {
        #expect(DashboardEmptyValues.isEmpty(slot(.bodyFat).metric, state: states[.bodyFat]))
        #expect(DashboardEmptyValues.isEmpty(slot(.vo2Max).metric, state: states[.vo2Max]))
        #expect(!DashboardEmptyValues.isEmpty(slot(.weight).metric, state: .loading))
        #expect(!DashboardEmptyValues.isEmpty(slot(.weight).metric, state: .unknown))
        #expect(!DashboardEmptyValues.isEmpty(slot(.weight).metric, state: nil))
    }

    @Test("steps walked today and last night's sleep are values")
    func ownSources() {
        let empty = MetricDataState.empty(reason: .noData)
        #expect(!DashboardEmptyValues.isEmpty(slot(.steps).metric, state: empty, liveTodaySteps: 812))
        #expect(DashboardEmptyValues.isEmpty(slot(.steps).metric, state: empty))
        #expect(!DashboardEmptyValues.isEmpty(slot(.sleep, latest: 7.2).metric, state: empty))
        #expect(DashboardEmptyValues.isEmpty(slot(.sleep).metric, state: empty))
    }

    @Test("without the line the grid is untouched, with it the empty tiles leave")
    func standing() {
        let slots = [slot(.weight, latest: 72), slot(.bodyFat), slot(.vo2Max)]
        let phone = DashboardEmptyValues.standing(slots, states: states, isSummedUp: false)
        #expect(phone.map(\.metric.kind) == [.weight, .bodyFat, .vo2Max])
        let wide = DashboardEmptyValues.standing(slots, states: states, isSummedUp: true)
        #expect(wide.map(\.metric.kind) == [.weight])
    }

    @Test("the line names every empty metric once, in the grid's order")
    func missing() {
        let slots = [slot(.vo2Max), slot(.weight, latest: 72), slot(.bodyFat), slot(.vo2Max)]
        #expect(DashboardEmptyValues.missing(slots, states: states) == [.vo2Max, .bodyFat])
    }

    @Test("the names read as one phrase, a name shared by two metrics once")
    func phrase() {
        let german = Locale(identifier: "de_DE")
        #expect(HLEmptyValuesRow.phrase(["Körperfett", "VO₂max", "Körperfett"], locale: german) == "Körperfett und VO₂max")
        #expect(HLEmptyValuesRow.phrase(["Puls"], locale: german) == "Puls")
    }

    @Test("a long line names three and counts the rest")
    func longPhrase() {
        let german = Locale(identifier: "de_DE")
        let more: (Int) -> String = { "\($0) weitere" }
        let names = (1 ... 18).map { "M\($0)" }
        #expect(HLEmptyValuesRow.phrase(names, locale: german, more: more) == "M1, M2, M3 und 15 weitere")
        // One left over is named, not counted.
        #expect(HLEmptyValuesRow.phrase(Array(names.prefix(4)), locale: german, more: more) == "M1, M2, M3 und M4")
        #expect(HLEmptyValuesRow.phrase(Array(names.prefix(5)), locale: german, more: more) == "M1, M2, M3 und 2 weitere")
        // Without a counter (what VoiceOver says) every name stands.
        #expect(HLEmptyValuesRow.phrase(names, locale: german).contains("M18"))
    }
}
