import Foundation
@testable import HealthLog
import Testing

/// **Server 1.51 (#242, HealthLog#2113): the pulse card names its statistic.**
///
/// `GET /api/dashboard/summary` fills the `pulse` card with the resting heart
/// rate once the account has resting rows and says so in `pulseMeasure`
/// (`RESTING_HEART_RATE` | `PULSE`). No field, `null` or an unknown name read
/// as the raw pulse. A resting card is labelled, spoken and opened as the
/// resting heart rate (``PulseMeasureRule``).
@Suite("Server 1.51 — pulse card names its statistic")
struct PulseMeasureTests {
    private static func cardJSON(_ pulseMeasure: String?) -> String {
        let field = pulseMeasure.map { #","pulseMeasure":\#($0)"# } ?? ""
        return #"""
        {"id":"pulse","kind":"pulse","titleKey":"dashboard.metric.title.pulse","unitKey":"dashboard.metric.unit.bpm",
         "latestValue":58,"secondaryValue":null,"trend":"down","sparkline":[61,60,58],
         "updatedAt":"2026-12-15T06:00:00.000Z","trendWindowDays":30
        """# + field + "}"
    }

    private static func summaryJSON(_ pulseMeasure: String?) -> Data {
        let head = #"""
        {"greeting":{"salutation":"Hi","date":"2026-12-15T08:00:00.000Z"},
         "compliance":{"scheduledToday":0,"takenToday":0},
         "highlightInsight":null,
         "metrics":[{"id":"weight","kind":"weight","title":"Gewicht","latestValue":72.4,"secondaryValue":null,
                     "unit":"kg","trend":"flat","sparkline":[],"updatedAt":null},
        """#
        let tail = #"],"lastUpdated":"2026-12-15T08:00:00.000Z"}"#
        return Data((head + cardJSON(pulseMeasure) + tail).utf8)
    }

    private static func card(_ pulseMeasure: String?) throws -> DashboardMetric {
        try JSONDecoder.hlDefault.decode(DashboardMetric.self, from: Data(cardJSON(pulseMeasure).utf8))
    }

    private static var restingTitle: String {
        String(localized: MetricKind.restingHeartRate.descriptor.title)
    }

    private static var pulseTitle: String {
        DashboardMetric.resolve(key: "dashboard.metric.title.pulse", legacy: nil)
    }

    // MARK: - Decode

    @Test("RESTING_HEART_RATE: the card carries the resting heart rate and is titled by it")
    func decodesResting() throws {
        let card = try Self.card(#""RESTING_HEART_RATE""#)
        #expect(card.kind == .pulse, "The card keeps its layout identity.")
        #expect(card.pulseMeasure == .restingHeartRate)
        #expect(PulseMeasureRule.shownKind(of: card) == .restingHeartRate)
        #expect(card.title == Self.restingTitle)
        #expect(card.latestValue == 58)
        #expect(card.sparkline == [61, 60, 58])
    }

    @Test("PULSE: the card is the raw pulse")
    func decodesPulse() throws {
        let card = try Self.card(#""PULSE""#)
        #expect(card.pulseMeasure == .pulse)
        #expect(PulseMeasureRule.shownKind(of: card) == .pulse)
        #expect(card.title == Self.pulseTitle)
    }

    @Test("without the field, with null or an unknown name the card reads as the raw pulse")
    func decodesMissingAndUnknownAsPulse() throws {
        for wire in [nil, "null", #""HEART_RATE_SOMETHING_NEW""#, "42"] {
            let card = try Self.card(wire)
            #expect(card.pulseMeasure == nil, "\(String(describing: wire))")
            #expect(PulseMeasureRule.shownKind(of: card) == .pulse, "\(String(describing: wire))")
            #expect(card.title == Self.pulseTitle, "\(String(describing: wire))")
        }
        // The whole summary still decodes, and the card is not dropped.
        let summary = try JSONDecoder.hlDefault.decode(
            DashboardSummary.self,
            from: Self.summaryJSON(#""HEART_RATE_SOMETHING_NEW""#)
        )
        #expect(summary.metrics.map(\.kind) == [.weight, .pulse])
    }

    @Test("the wire names map onto the two kinds and nothing else")
    func wireNames() {
        #expect(PulseMeasureRule.kind(forWire: "RESTING_HEART_RATE") == .restingHeartRate)
        #expect(PulseMeasureRule.kind(forWire: "PULSE") == .pulse)
        #expect(PulseMeasureRule.kind(forWire: "HEART_RATE_VARIABILITY") == nil)
        #expect(PulseMeasureRule.kind(forWire: "resting_heart_rate") == nil)
    }

    // MARK: - Label on Today

    /// The tile `DashboardStore` synthesizes for a layout row the summary
    /// does not carry: no value, no sparkline.
    private func placeholder(_ kind: MetricKind) -> DashboardMetric {
        DashboardMetric(
            id: "synth-\(kind.rawValue)-3", kind: kind, title: String(localized: kind.descriptor.title),
            latestValue: nil, secondaryValue: nil, unit: "bpm", trend: .unknown, sparkline: [], updatedAt: nil
        )
    }

    @Test("a resting card becomes the resting tile in the pulse slot, without the digest")
    func restingCardLabelsThePulseSlot() throws {
        let card = try Self.card(#""RESTING_HEART_RATE""#)
        let weight = DashboardMetric(
            id: "weight", kind: .weight, title: "Gewicht", latestValue: 72.4, secondaryValue: nil,
            unit: "kg", trend: .flat, sparkline: [], updatedAt: nil
        )
        let slots = DashboardPulseTileSource.slots(
            for: [weight, card, placeholder(.restingHeartRate)],
            digest: nil,
            pulseTileVisible: true
        )
        #expect(slots.map(\.layoutKind) == [.weight, .pulse], "The synthesized resting tile steps aside.")
        let tile = slots[1].metric
        #expect(tile.kind == .restingHeartRate, "Title, VoiceOver, state and detail follow the kind.")
        #expect(tile.title == Self.restingTitle)
        #expect(tile.latestValue == 58, "The web tile's figure, not the placeholder's nothing.")
        #expect(tile.sparkline == [61, 60, 58])
        #expect(tile.trend == .down)
        #expect(tile.trendWindowDays == 30)
        #expect(tile.id == card.id)
    }

    @Test("a pulse card, or one without the field, keeps the pulse label without resting data")
    func pulseCardKeepsPulse() throws {
        for wire in [#""PULSE""#, nil] {
            let card = try Self.card(wire)
            let slots = DashboardPulseTileSource.slots(for: [card], digest: nil, pulseTileVisible: true)
            #expect(slots.map(\.metric.kind) == [.pulse], "\(String(describing: wire))")
            #expect(slots.first?.metric.title == Self.pulseTitle)
            #expect(PulseMeasureRule.tile(for: card) == card, "Nothing to relabel.")
        }
    }

    @Test("a hidden pulse tile swaps nothing: the resting tile keeps its own slot")
    func hiddenPulseTileSwapsNothing() throws {
        let card = try Self.card(#""RESTING_HEART_RATE""#)
        let resting = placeholder(.restingHeartRate)
        let slots = DashboardPulseTileSource.slots(for: [card, resting], digest: nil, pulseTileVisible: false)
        #expect(slots.map(\.layoutKind) == [.pulse, .restingHeartRate])
        #expect(slots.map(\.metric.kind) == [.pulse, .restingHeartRate])
    }

    // MARK: - Update path

    @Test("a summary cached by an older build, without the field, reads as the raw pulse")
    func oldCacheReadsAsPulse() throws {
        // What a build before #242 wrote: the card without `pulseMeasure`.
        let old = try JSONDecoder.hlDefault.decode(DashboardSummary.self, from: Self.summaryJSON(nil))
        let oldPayload = try JSONEncoder.hlDefault.encode(old)
        #expect(oldPayload.range(of: Data("pulseMeasure".utf8)) == nil)
        let cached = try JSONDecoder.hlDefault.decode(DashboardSummary.self, from: oldPayload)
        let card = try #require(cached.metrics.first { $0.kind == .pulse })
        #expect(card.pulseMeasure == nil)
        #expect(PulseMeasureRule.shownKind(of: card) == .pulse)
        #expect(cached == old)
    }

    @Test("a cached resting card stays one through the SWR round trip")
    func restingSurvivesTheCache() throws {
        for wire in [#""RESTING_HEART_RATE""#, #""PULSE""#] {
            let fresh = try JSONDecoder.hlDefault.decode(DashboardSummary.self, from: Self.summaryJSON(wire))
            let cached = try JSONDecoder.hlDefault.decode(
                DashboardSummary.self,
                from: JSONEncoder.hlDefault.encode(fresh)
            )
            #expect(cached == fresh, "\(wire)")
            let card = try #require(cached.metrics.first { $0.kind == .pulse })
            #expect(card.pulseMeasure == fresh.metrics.first { $0.kind == .pulse }?.pulseMeasure)
        }
        let resting = try JSONDecoder.hlDefault.decode(
            DashboardSummary.self,
            from: JSONEncoder.hlDefault.encode(
                JSONDecoder.hlDefault.decode(DashboardSummary.self, from: Self.summaryJSON(#""RESTING_HEART_RATE""#))
            )
        )
        let card = try #require(resting.metrics.first { $0.kind == .pulse })
        #expect(card.title == Self.restingTitle)
        #expect(PulseMeasureRule.shownKind(of: card) == .restingHeartRate)
    }
}
