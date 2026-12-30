import CoreGraphics
@testable import HealthLog
import SwiftUI
import Testing

/// The derived values of the Insights overview (cardio fitness, vascular
/// age, HRV balance) as metric tiles (#334): two on every phone as
/// before, never three over the open Duo's fold, all three in one row where
/// the readable page holds them, two from AX1 and one from AX3.
@MainActor
@Suite("Insights score grid")
struct InsightsScoreGridTests {
    nonisolated static let widths: [CGFloat] = [320, 440, 466, 540, 669, 744, 834, 1032, 1133, 1376]

    /// The overview is a readable page: its content is the window less the
    /// margins, at most the readable width.
    private static func content(_ window: CGFloat) -> CGFloat {
        min(window - 2 * HLLayout.pageMargin, HLLayout.readableWidth)
    }

    @Test(
        "three values per window width: two on the phone and the open Duo, one row from the iPad mini",
        arguments: zip(widths, [1, 2, 2, 2, 2, 3, 3, 3, 3, 3])
    )
    func threeValues(window: CGFloat, expected: Int) {
        let grid = InsightsScoreCardsBlock.grid(.large)
        let width = Self.content(window)
        #expect(grid.columns(width: width, itemCount: 3) == expected)
        // Never a hole beside them: few tiles share the row.
        if expected == 3 {
            #expect(abs(grid.rowWidth(width: width, count: 3) - width) <= 0.5)
        }
    }

    @Test("two values share the row wherever two columns stand", arguments: widths)
    func twoValues(window: CGFloat) {
        let grid = InsightsScoreCardsBlock.grid(.large)
        let width = Self.content(window)
        let count = grid.columns(width: width, itemCount: 2)
        #expect(count == (width >= 2 * HLTileRole.metric.minimumWidth + HLLayout.tileGap ? 2 : 1))
    }

    @Test("on the phone (440) two tiles of 196 pt, split by the 16 pt tile gap")
    func phoneUnchanged() {
        let grid = InsightsScoreCardsBlock.grid(.large)
        #expect(grid.columns(width: 408) == 2)
        #expect(grid.tileWidth(width: 408) == (408 - HLLayout.tileGap) / 2)
        #expect(grid.tileWidth(width: 408) == 196)
        #expect(grid.rowWidth(width: 408) == 408)
    }

    @Test("two columns from AX1, one full-width column from AX3", arguments: widths)
    func accessibility(window: CGFloat) {
        let width = Self.content(window)
        #expect(InsightsScoreCardsBlock.grid(.accessibility1).columns(width: width) <= 2)
        let one = InsightsScoreCardsBlock.grid(.accessibility3)
        #expect(one.columns(width: width) == 1)
        #expect(one.tileWidth(width: width) == width)
    }

    @Test("the tiles show the server's delta and band, and nothing without them")
    func models() throws {
        func dto(_ metric: String, _ value: DerivedMetricDTO.Value?) -> DerivedMetricDTO {
            DerivedMetricDTO(
                metric: metric, status: value == nil ? "insufficient" : "ok", value: value,
                coverage: .init(requiredInputs: 1, presentInputs: 1, historyDays: 30, missing: []),
                confidence: value == nil ? nil : .init(score: 80, band: "high"),
                provenance: .init(inputs: [], source: "DAY", windowDays: 30, computedAt: .now),
                reason: value == nil ? "insufficient_components" : nil
            )
        }
        let fitness = try #require(InsightsDerivedValueTileModel.make(dto("FITNESS_AGE", .init(fitnessAgeDeltaYears: -3.4))))
        #expect(fitness.value == "3")
        #expect(fitness.unit == String(localized: "yr younger"))
        #expect(fitness.spokenLabel.hasPrefix(InsightsDerivedCopy.title(for: "FITNESS_AGE")))
        let vascular = try #require(InsightsDerivedValueTileModel.make(dto("VASCULAR_AGE_DELTA", .init(score: 50, deltaYears: 2))))
        #expect(vascular.value == "2")
        #expect(vascular.unit == String(localized: "yr above"))
        let level = try #require(InsightsDerivedValueTileModel.make(dto("VASCULAR_AGE_DELTA", .init(score: 50, deltaYears: 0.2))))
        #expect(level.value == "0")
        #expect(level.unit == String(localized: "yr in line"))
        let hrv = try #require(InsightsDerivedValueTileModel.make(dto("HRV_BALANCE", .init(score: 50, band: "balanced"))))
        #expect(hrv.value == String(localized: "hrvBalance.short.balanced"))
        #expect(hrv.unit == nil)
        // Nothing honest to show: no tile.
        #expect(InsightsDerivedValueTileModel.make(dto("FITNESS_AGE", nil)) == nil)
        #expect(InsightsDerivedValueTileModel.make(dto("HRV_BALANCE", .init(score: 50))) == nil)
        #expect(InsightsDerivedValueTileModel.make(dto("READINESS", .init(score: 70))) == nil)
    }
}
