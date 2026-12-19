import Foundation
@testable import HealthLog
import Testing

/// **#209 (server 1.50)**: `timeline` on each session of
/// `GET /api/sleep/night` against `SleepNightResource` of the server change
/// (`fix/150-hypnogram-source`). A reconstructed WHOOP night that another
/// writer (the WHOOP app's asleep and awake times in Apple Health) recorded an
/// order for draws that order, named by its source; the night's totals,
/// source and score stay its own. The update path: a 1.49 server sends no key
/// and the card stays as it was.
@Suite("Server 1.50: sleep night timeline from another writer")
struct SleepNightTimelineContractTests {
    /// A WHOOP night sent as totals, laid back to back at ingest.
    static let reconstructed = #"""
    {"night":"2026-11-24","source":"WHOOP","start":"2026-11-23T22:00:00.000Z",
     "end":"2026-11-24T06:00:00.000Z","asleepMinutes":420,"inBedMinutes":480,"awakeMinutes":60,
     "awakenings":0,"stages":{"AWAKE":60,"CORE":240,"DEEP":90,"REM":90},
     "segments":[{"stage":"DEEP","start":"2026-11-23T22:00:00.000Z","end":"2026-11-23T23:30:00.000Z","minutes":90},
                 {"stage":"CORE","start":"2026-11-23T23:30:00.000Z","end":"2026-11-24T03:30:00.000Z","minutes":240},
                 {"stage":"REM","start":"2026-11-24T03:30:00.000Z","end":"2026-11-24T05:00:00.000Z","minutes":90},
                 {"stage":"AWAKE","start":"2026-11-24T05:00:00.000Z","end":"2026-11-24T06:00:00.000Z","minutes":60}],
     "reconstructed":true,"sourceDiscrepancy":null,"timeZone":null,
     "timeline":TIMELINE}
    """#

    /// The order the WHOOP app wrote to Apple Health for the same sleep:
    /// asleep, one awakening before dawn, asleep again. Starts a little later
    /// and ends a little earlier than the WHOOP span.
    static let timeline = #"""
    {"source":"APPLE_HEALTH","deviceType":null,
     "start":"2026-11-23T22:30:00.000Z","end":"2026-11-24T05:30:00.000Z","awakenings":1,
     "segments":[{"stage":"ASLEEP","start":"2026-11-23T22:30:00.000Z","end":"2026-11-24T03:30:00.000Z","minutes":300},
                 {"stage":"AWAKE","start":"2026-11-24T03:30:00.000Z","end":"2026-11-24T04:30:00.000Z","minutes":60},
                 {"stage":"ASLEEP","start":"2026-11-24T04:30:00.000Z","end":"2026-11-24T05:30:00.000Z","minutes":60}]}
    """#

    static func session(timeline: String) -> String {
        reconstructed.replacingOccurrences(of: "TIMELINE", with: timeline)
    }

    static let overlays = #"""
    {"from":"2026-11-23T22:00:00.000Z","to":"2026-11-24T06:00:00.000Z","bucketMinutes":60,"metrics":[
      {"kind":"pulse","type":"PULSE","unit":"bpm","source":"WHOOP",
       "points":[{"at":"2026-11-23T22:00:00.000Z","value":64,"min":64,"max":64},
                 {"at":"2026-11-23T23:00:00.000Z","value":60,"min":60,"max":60},
                 {"at":"2026-11-24T00:00:00.000Z","value":56,"min":56,"max":56},
                 {"at":"2026-11-24T01:00:00.000Z","value":54,"min":54,"max":54},
                 {"at":"2026-11-24T02:00:00.000Z","value":54,"min":54,"max":54},
                 {"at":"2026-11-24T03:00:00.000Z","value":56,"min":56,"max":56},
                 {"at":"2026-11-24T04:00:00.000Z","value":58,"min":58,"max":58},
                 {"at":"2026-11-24T05:00:00.000Z","value":60,"min":60,"max":60},
                 {"at":"2026-11-24T06:00:00.000Z","value":62,"min":62,"max":62}],
       "nightValue":null,"summary":{"min":54,"max":64,"avg":58.2}}
    ]}
    """#

    private func night(_ json: String) throws -> SleepNightDTO {
        try JSONDecoder.hlDefault.decode(SleepNightDTO.self, from: Data(json.utf8))
    }

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    // MARK: - Decoding

    @Test("the timeline decodes on the main night and on a nap")
    func decodes() throws {
        let session = Self.session(timeline: Self.timeline)
        let dto = try night(#"{"main":\#(session),"naps":[\#(session)],"overlays":null}"#)
        let timeline = try #require(dto.main?.timeline)
        #expect(timeline.source == "APPLE_HEALTH")
        #expect(timeline.deviceType == nil)
        #expect(try timeline.start == date("2026-11-23T22:30:00Z"))
        #expect(try timeline.end == date("2026-11-24T05:30:00Z"))
        #expect(timeline.awakenings == 1)
        #expect(timeline.segments.map(\.stage) == [.asleep, .awake, .asleep])
        #expect(dto.naps.first?.timeline == timeline)
    }

    @Test("update path: no key (1.49), null, or a broken block keep the night without a timeline")
    func tolerantDecode() throws {
        let measured = SleepNightOverlayContractTests.main
        let old = try night(#"{"main":\#(measured),"naps":[]}"#)
        #expect(old.main?.timeline == nil)
        #expect(old.main?.segments.count == 4)
        let none = try night(#"{"main":\#(Self.session(timeline: "null")),"naps":[]}"#)
        #expect(none.main?.timeline == nil)
        #expect(none.main?.reconstructed == true)
        let broken = try night(#"{"main":\#(Self.session(timeline: #"{"start":"x"}"#)),"naps":[]}"#)
        #expect(broken.main?.timeline == nil)
        #expect(broken.main?.asleepMinutes == 420)
        // An unknown future stage drops that one span, not the timeline.
        let future = Self.timeline.replacingOccurrences(of: #""stage":"AWAKE""#, with: #""stage":"LIGHT_NAP""#)
        let lossy = try night(#"{"main":\#(Self.session(timeline: future)),"naps":[]}"#)
        #expect(lossy.main?.timeline?.segments.map(\.stage) == [.asleep, .asleep])
    }

    // MARK: - The three cases

    @Test("a measured night draws its own segments, with no source line")
    func measuredNight() throws {
        let main = try #require(night(#"{"main":\#(SleepNightOverlayContractTests.main),"naps":[]}"#).main)
        #expect(SleepHypnogramScreen.chartSession(for: main) == main)
        #expect(SleepHypnogramScreen.timelineSourceCaption(for: main) == nil)
    }

    @Test("a reconstructed night with a timeline draws it over its span; totals, source and score stay the night's")
    func reconstructedWithTimeline() throws {
        let main = try #require(night(#"{"main":\#(Self.session(timeline: Self.timeline)),"naps":[]}"#).main)
        let chart = try #require(SleepHypnogramScreen.chartSession(for: main))
        let timeline = try #require(main.timeline)
        #expect(chart.start == timeline.start)
        #expect(chart.end == timeline.end)
        #expect(chart.segments == timeline.segments)
        #expect(chart.awakenings == 1)
        #expect(chart.source == "WHOOP")
        #expect(chart.asleepMinutes == 420)
        #expect(chart.stages == main.stages)
        #expect(SleepHypnogramScreen.drawsTimeline(main))
        // The lane chart draws every timeline span inside its own span.
        #expect(SleepHypnogramLayout.positionedSegments(for: chart).map(\.stage) == [.asleep, .awake, .asleep])
        let caption = try #require(SleepHypnogramScreen.timelineSourceCaption(for: main))
        #expect(caption == String(localized: "sleep.hypnogram.timelineSource \("Apple Health")"))
        #expect(caption.contains("Apple Health"))
        // The legend lists the drawn lanes beside the night's own stages.
        let legend = Set(SleepHypnogramScreen.legendSegments(for: main).map(\.stage))
        #expect(legend == [.asleep, .awake, .core, .deep, .rem])
    }

    @Test("a reconstructed night without a timeline keeps the totals, as before")
    func reconstructedWithoutTimeline() throws {
        let main = try #require(night(#"{"main":\#(Self.session(timeline: "null")),"naps":[]}"#).main)
        #expect(SleepHypnogramScreen.chartSession(for: main) == nil)
        #expect(!SleepHypnogramScreen.drawsTimeline(main))
        #expect(SleepHypnogramScreen.timelineSourceCaption(for: main) == nil)
        #expect(SleepHypnogramScreen.legendSegments(for: main) == main.segments)
        #expect(!SleepHypnogramLayout.distribution(for: main).isEmpty)
        // An empty or inverted timeline is no order to draw either.
        let empty = Self.timeline.replacingOccurrences(
            of: #""end":"2026-11-24T05:30:00.000Z""#, with: #""end":"2026-11-23T22:30:00.000Z""#
        )
        let inverted = try #require(night(#"{"main":\#(Self.session(timeline: empty)),"naps":[]}"#).main)
        #expect(SleepHypnogramScreen.chartSession(for: inverted) == nil)
    }

    @Test("a nap with a timeline follows the same rule")
    func nap() throws {
        let session = Self.session(timeline: Self.timeline)
        let dto = try night(#"{"main":null,"naps":[\#(session)]}"#)
        let nap = try #require(dto.naps.first)
        let chart = try #require(SleepHypnogramScreen.chartSession(for: nap))
        #expect(chart.start == nap.timeline?.start)
        #expect(SleepHypnogramScreen.timelineSourceCaption(for: nap) != nil)
        #expect(dto.overlays == nil)
    }

    // MARK: - Overlays

    @Test("overlays come back on a reconstructed night with a timeline and lie over its span")
    func overlaysOverTimeline() throws {
        let dto = try night(#"{"main":\#(Self.session(timeline: Self.timeline)),"naps":[],"overlays":\#(Self.overlays)}"#)
        let overlays = try #require(dto.overlays)
        let main = try #require(dto.main)
        let chart = try #require(SleepHypnogramScreen.chartSession(for: main))
        let lines = SleepHypnogramScreen.overlayLines(overlays, shown: [.pulse], over: chart)
        let runs = try #require(lines.first?.runs)
        let samples = runs.flatMap { $0 }
        // 22:30 (edge) ... 05:30 (edge): nothing before or after the timeline.
        #expect(try samples.first?.at == date("2026-11-23T22:30:00Z"))
        #expect(try samples.last?.at == date("2026-11-24T05:30:00Z"))
        #expect(samples.allSatisfy { $0.at >= chart.start && $0.at <= chart.end })
        #expect(samples.first?.value == 62)

        let without = try night(#"{"main":\#(Self.session(timeline: "null")),"naps":[],"overlays":\#(Self.overlays)}"#)
        #expect(without.overlays == nil)
    }

    // MARK: - Accessibility

    @Test("the chart's label names the source and the timeline's awakenings")
    func accessibilityLabel() throws {
        let main = try #require(night(#"{"main":\#(Self.session(timeline: Self.timeline)),"naps":[]}"#).main)
        let label = SleepHypnogramScreen.chartAccessibilityLabel(for: main)
        #expect(label.hasPrefix(String(localized: "sleep.hypnogram.a11y")))
        #expect(label.contains(String(localized: "sleep.hypnogram.timelineSource \("Apple Health")")))
        let woke = String(localized: "sleep.hypnogram.a11y.awakenings \(1)")
        #expect(label.contains(woke))
        // The night's own count is 0 on a reconstructed night; the label does
        // not read it.
        #expect(!label.contains(String(localized: "sleep.hypnogram.a11y.awakenings \(0)")))

        let measured = try #require(night(#"{"main":\#(SleepNightOverlayContractTests.main),"naps":[]}"#).main)
        let measuredLabel = SleepHypnogramScreen.chartAccessibilityLabel(for: measured)
        #expect(measuredLabel.contains(String(localized: "sleep.hypnogram.a11y.awakenings \(2)")))
        #expect(!measuredLabel.contains("Apple Health"))
    }
}
