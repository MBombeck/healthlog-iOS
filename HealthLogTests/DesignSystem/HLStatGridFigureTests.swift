@testable import HealthLog
import SwiftUI
import Testing

/// #259: key figures of workouts, a night and the same-time comparison
/// stand in the statistic raster of every detail page.
@Suite("HLStatGrid — figures with words and lengths of time (#259)")
@MainActor
struct HLStatGridFigureTests {
    private func columns(_ count: Int, width: CGFloat, size: DynamicTypeSize = .large) -> Int {
        HLStatGrid.columns(for: count, at: size, width: width, minimum: HLLayout.statCellWideMinWidth)
    }

    @Test("Four figures of a night stand two by two on a phone, side by side on a wide page")
    func night() {
        #expect(columns(4, width: 256) == 2, "a card on a 320 pt window")
        #expect(columns(4, width: 376) == 2, "a card on the phone: no cell alone in the second row")
        #expect(columns(4, width: 656) == 4, "a card in reading width")
    }

    @Test("A workout's figures never leave one cell alone where one column fewer closes the row")
    func workout() {
        #expect(columns(2, width: 408) == 2)
        #expect(columns(6, width: 408) == 3)
        #expect(columns(4, width: 408) == 2)
        #expect(columns(6, width: 688) == 4)
        #expect(columns(4, width: 408, size: .accessibility2) == 2)
    }

    @Test("At the accessibility sizes a word gets the room it needs, from AX3 on the whole row")
    func largeType() {
        #expect(columns(4, width: 256, size: .accessibility1) == 1, "a card on a 320 pt window")
        #expect(columns(4, width: 338, size: .accessibility1) == 2, "a card on a 402 pt window")
        for size in [DynamicTypeSize.accessibility3, .accessibility5] {
            #expect(columns(4, width: 338, size: size) == 1)
            #expect(columns(4, width: 688, size: size) == 1)
        }
        // Min, Ø, Max, Median are short at every size and stay two by two.
        #expect(HLStatGrid.columns(for: 4, at: .accessibility5, width: 338) == 2)
    }

    @Test("Short figures keep their one row")
    func shortFigures() {
        #expect(HLStatGrid.columns(for: 4, at: .large, width: 376) == 4)
        #expect(HLStatGrid.columns(for: 4, at: .large, width: 256) == 4)
    }

    @Test("A number and its unit part into the cell's two lines")
    func numberCell() {
        let german = Locale(identifier: "de_DE")
        let distance = HLStatCell(label: "Strecke", value: 12.345, unit: .kilometers, fractionDigits: 1 ... 1, locale: german)
        #expect(distance.value == "12,3")
        #expect(distance.unit == "km")
        let steps = HLStatCell(label: "Schritte", value: 4200, unit: .plain, fractionDigits: 0 ... 0, locale: german)
        #expect(steps.unit?.isEmpty != false)
        let usual = HLStatCell(label: "Üblich", value: 4200, unit: .plain, note: "3.100 bis 5.200", locale: german)
        #expect(HLStatTile.spokenText(usual).hasSuffix("3.100 bis 5.200"))
    }

    @Test("A workout names each figure once and leaves out what it does not carry")
    func workoutFigures() {
        func workout(elevation: Double?, gain: Double?) -> WorkoutListEntryDTO {
            WorkoutListEntryDTO(
                id: "w", sportType: "running", startedAt: nil, endedAt: nil,
                durationSec: 1800, distanceM: 5000, activeEnergyKcal: 0,
                avgHr: 140, maxHr: nil, elevationM: elevation, source: "WHOOP", externalId: nil,
                metadata: WorkoutMetadataDTO(percentRecorded: 0.97, altitudeGainMeter: gain)
            )
        }
        let both = WorkoutDetailView.figureCells(workout(elevation: 80, gain: 75))
        #expect(Set(both.map(\.id)).count == both.count, "one cell per figure")
        #expect(both.count == 4, "distance, mean pulse, elevation, recorded share")
        #expect(both.contains { $0.value == "80" })
        #expect(WorkoutDetailView.figureCells(workout(elevation: nil, gain: 75)).contains { $0.value == "75" })
        #expect(WorkoutDetailView.figureCells(workout(elevation: nil, gain: nil)).count == 3)
    }
}
