import Foundation
@testable import HealthLog
import Testing

/// **Server 1.50 B (#197)**: `overlays` on `GET /api/sleep/night`
/// against the `SleepNightOverlays` shape of `release/v1.50.0`, the choice of
/// at most two lines, the web's gap rule, the unit conversion of the text, and
/// the update path against 1.49 (no `overlays` key: the card stays as it was).
@Suite("Server 1.50 B: sleep night overlays contract")
struct SleepNightOverlayContractTests {
    static let main = #"""
    {"night":"2026-11-24","source":"APPLE_HEALTH","start":"2026-11-23T22:00:00.000Z",
     "end":"2026-11-24T06:00:00.000Z","asleepMinutes":440,"inBedMinutes":480,"awakeMinutes":40,
     "awakenings":2,"stages":{"CORE":300,"DEEP":60,"REM":80},
     "segments":[{"stage":"CORE","start":"2026-11-23T22:00:00.000Z","end":"2026-11-24T01:00:00.000Z","minutes":180},
                 {"stage":"DEEP","start":"2026-11-24T01:00:00.000Z","end":"2026-11-24T02:00:00.000Z","minutes":60},
                 {"stage":"REM","start":"2026-11-24T02:00:00.000Z","end":"2026-11-24T03:20:00.000Z","minutes":80},
                 {"stage":"CORE","start":"2026-11-24T03:20:00.000Z","end":"2026-11-24T06:00:00.000Z","minutes":160}],
     "reconstructed":false}
    """#

    static let overlays = #"""
    {"from":"2026-11-23T21:45:00.000Z","to":"2026-11-24T06:15:00.000Z","bucketMinutes":5,"metrics":[
      {"kind":"pulse","type":"PULSE","unit":"bpm","source":"APPLE_HEALTH",
       "points":[{"at":"2026-11-23T22:00:00.000Z","value":62,"min":60,"max":64},
                 {"at":"2026-11-23T22:05:00.000Z","value":58,"min":57,"max":59},
                 {"at":"2026-11-23T22:15:00.000Z","value":56,"min":55,"max":57},
                 {"at":"2026-11-24T01:00:00.000Z","value":54,"min":53,"max":55}],
       "nightValue":null,"summary":{"min":53,"max":64,"avg":57.5}},
      {"kind":"hrv","type":"HEART_RATE_VARIABILITY","unit":"ms","source":"GARMIN",
       "points":[],"nightValue":42,"summary":null},
      {"kind":"skinTemperature","type":"BODY_TEMPERATURE_DEVIATION","unit":"°C","source":"OURA",
       "points":[],"nightValue":0.5,"summary":null},
      {"kind":"roomTemperature","type":"INDOOR_TEMPERATURE","unit":"°C","source":"NETATMO",
       "points":[{"at":"2026-11-23T22:00:00.000Z","value":19.5,"min":19.4,"max":19.6}],
       "nightValue":null,"summary":{"min":19.5,"max":19.5,"avg":19.5}},
      {"kind":"bloodFlow","type":"X","unit":"","source":"X","points":[],"nightValue":1,"summary":null}
    ]}
    """#

    private func night(_ json: String) throws -> SleepNightDTO {
        try JSONDecoder.hlDefault.decode(SleepNightDTO.self, from: Data(json.utf8))
    }

    @Test("the overlays decode: lines with series, single night values apart, an unknown kind drops alone")
    func decodes() throws {
        let dto = try night(#"{"main":\#(Self.main),"naps":[],"overlays":\#(Self.overlays)}"#)
        let overlays = try #require(dto.overlays)
        #expect(overlays.bucketMinutes == 5)
        #expect(overlays.metrics.map(\.kind) == [.pulse, .hrv, .skinTemperature, .roomTemperature])
        #expect(overlays.lines.map(\.kind) == [.pulse, .roomTemperature])
        #expect(overlays.nightValues.map(\.kind) == [.hrv, .skinTemperature])
        #expect(overlays.metrics[0].summary == .init(min: 53, max: 64, avg: 57.5))
        #expect(overlays.metrics[1].nightValue == 42)
    }

    @Test("update path: 1.49 sends no key, 1.50 sends null; both show nothing and the night stays")
    func absentOrNull() throws {
        let old = try night(#"{"main":\#(Self.main),"naps":[]}"#)
        #expect(old.overlays == nil)
        #expect(old.main != nil)
        let none = try night(#"{"main":\#(Self.main),"naps":[],"overlays":null}"#)
        #expect(none.overlays == nil)
        let broken = try night(#"{"main":\#(Self.main),"naps":[],"overlays":{"from":"x"}}"#)
        #expect(broken.overlays == nil)
        #expect(broken.main != nil)
    }

    @Test("a reconstructed night shows no lines even if a block came along")
    func reconstructedNight() throws {
        let reconstructed = Self.main.replacingOccurrences(of: #""reconstructed":false"#, with: #""reconstructed":true"#)
        let dto = try night(#"{"main":\#(reconstructed),"naps":[],"overlays":\#(Self.overlays)}"#)
        #expect(dto.overlays == nil)
    }

    // MARK: - Choosing

    @Test("at most two lines: a third drops the first chosen; off removes; a kind the night lacks stays chosen")
    func selection() throws {
        typealias S = SleepNightOverlaySelection
        let dto = try night(#"{"main":\#(Self.main),"naps":[],"overlays":\#(Self.overlays)}"#)
        var chosen: [SleepNightOverlayKind] = []
        chosen = S.toggled(.pulse, chosen: chosen, shown: S.shown(chosen: chosen, overlays: dto.overlays))
        chosen = S.toggled(.roomTemperature, chosen: chosen, shown: S.shown(chosen: chosen, overlays: dto.overlays))
        #expect(chosen == [.pulse, .roomTemperature])
        chosen = S.toggled(.pulse, chosen: chosen, shown: S.shown(chosen: chosen, overlays: dto.overlays))
        #expect(chosen == [.roomTemperature])
        // Respiration is not in this night: chosen on another night, it stays.
        let carried: [SleepNightOverlayKind] = [.respiration, .pulse]
        #expect(S.shown(chosen: carried, overlays: dto.overlays) == [.pulse])
        #expect(S.toggled(.roomTemperature, chosen: carried, shown: [.pulse]) == [.pulse, .roomTemperature])
        // A single night value never shows as a line.
        #expect(S.shown(chosen: [.hrv], overlays: dto.overlays).isEmpty)
        #expect(S.shown(chosen: [.pulse], overlays: nil).isEmpty)
    }

    @Test("the stored choice is cleaned: unknown kinds, repeats and more than two")
    func storedChoice() {
        typealias S = SleepNightOverlaySelection
        #expect(S.decode(nil).isEmpty)
        #expect(S.decode("pulse,foo,pulse,hrv,spo2") == [.hrv, .spo2])
        #expect(S.decode(S.encode([.pulse, .hrv])) == [.pulse, .hrv])
    }

    // MARK: - Geometry (web `buildOverlayRows`)

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    @Test("a short gap is bridged, a long one breaks the line; the scale pads the range")
    func geometry() throws {
        let dto = try night(#"{"main":\#(Self.main),"naps":[],"overlays":\#(Self.overlays)}"#)
        let overlays = try #require(dto.overlays)
        let main = try #require(dto.main)
        let line = try #require(SleepNightOverlayGeometry.line(
            overlays.lines[0],
            gridFrom: overlays.from,
            bucketMinutes: overlays.bucketMinutes,
            sessionStart: main.start,
            sessionEnd: main.end
        ))
        // 22:00, 22:05, (22:10 bridged), 22:15, then a 2h45 gap, then 01:00.
        #expect(line.runs.count == 2)
        #expect(line.runs[0].count == 4)
        #expect(try line.runs[0][2].at == date("2026-11-23T22:10:00Z"))
        #expect(line.runs[0][2].value == 57)
        #expect(line.runs[1].map(\.value) == [54])
        // Range 54...62 padded by the larger of 15 % of the span (1.2), 2 %
        // of the top (1.24) and 0.5, as on the web: 52.76...63.24.
        #expect(abs(line.domain.lowerBound - 52.76) < 0.0001)
        #expect(abs(line.domain.upperBound - 63.24) < 0.0001)
        #expect(abs(SleepNightOverlayGeometry.position(52.76, in: line.domain, height: 4)) < 0.0001)
        #expect(abs(SleepNightOverlayGeometry.position(63.24, in: line.domain, height: 4) - 4) < 0.0001)
    }

    @Test("a flat line keeps a visible span; a degenerate scale sits in the middle")
    func flatLine() {
        #expect(SleepNightOverlayGeometry.position(5, in: 5 ... 5, height: 4) == 2)
        let metric = SleepNightOverlayMetric(
            kind: .roomTemperature, type: "INDOOR_TEMPERATURE", unit: "°C", source: "NETATMO",
            points: [.init(at: Date(timeIntervalSince1970: 600), value: 19.5, min: 19.5, max: 19.5)],
            nightValue: nil, summary: nil
        )
        let line = SleepNightOverlayGeometry.line(
            metric,
            gridFrom: Date(timeIntervalSince1970: 0),
            bucketMinutes: 5,
            sessionStart: Date(timeIntervalSince1970: 0),
            sessionEnd: Date(timeIntervalSince1970: 3600)
        )
        #expect(line?.domain == 19.0 ... 20.0)
    }

    // MARK: - Text in the account's unit

    private func metric(_ type: String, _ kind: SleepNightOverlayKind) -> SleepNightOverlayMetric {
        SleepNightOverlayMetric(
            kind: kind, type: type, unit: "°C", source: "OURA", points: [],
            nightValue: nil, summary: .init(min: 35.5, max: 36.5, avg: 36)
        )
    }

    @Test("temperatures read in °F on an imperial account; the deviation converts by its factor alone")
    @MainActor
    func units() {
        let imperial = UnitPreferences(system: .imperial)
        let wrist = SleepNightOverlayFormat.value(metric("WRIST_TEMPERATURE", .skinTemperature), 36, units: imperial)
        #expect(wrist.contains("96") && wrist.contains("°F"))
        let deviation = SleepNightOverlayFormat.value(metric("BODY_TEMPERATURE_DEVIATION", .skinTemperature), 0.5, units: imperial)
        #expect(deviation.hasPrefix("+0") && deviation.contains("9") && deviation.contains("°F"))
        let metricDeviation = SleepNightOverlayFormat.value(metric("BODY_TEMPERATURE_DEVIATION", .skinTemperature), 0.5, units: .standard)
        #expect(metricDeviation.hasPrefix("+0") && metricDeviation.contains("5") && metricDeviation.contains("°C"))
        let celsius = SleepNightOverlayFormat.value(metric("INDOOR_TEMPERATURE", .roomTemperature), 19.5, units: .standard)
        #expect(celsius.contains("19") && celsius.contains("°C"))
        let bare = SleepNightOverlayFormat.value(metric("WRIST_TEMPERATURE", .skinTemperature), 36, units: imperial, bare: true)
        #expect(!bare.contains("°"))
        // A type the app has no metric for keeps the server's unit.
        let unknown = SleepNightOverlayFormat.value(metric("NEW_TYPE", .pulse), 3, units: imperial)
        #expect(unknown.hasSuffix("°C"))
    }

    @Test("a chosen switch names its range; an unchosen one only the metric")
    @MainActor
    func chipTitle() {
        let wrist = metric("WRIST_TEMPERATURE", .skinTemperature)
        let off = SleepNightOverlayFormat.chipTitle(wrist, slot: nil, units: .standard)
        let on = SleepNightOverlayFormat.chipTitle(wrist, slot: 0, units: .standard)
        #expect(on.hasPrefix(off))
        #expect(on.count > off.count)
        #expect(on.contains("35") && on.contains("36"))
    }

    @Test("the card shows overlays only where it draws a measured timeline")
    func drawsTimeline() throws {
        let dto = try night(#"{"main":\#(Self.main),"naps":[]}"#)
        let main = try #require(dto.main)
        #expect(SleepHypnogramScreen.drawsTimeline(main))
        let empty = SleepSession(
            night: main.night, source: nil, start: main.start, end: main.end,
            asleepMinutes: nil, inBedMinutes: nil, awakeMinutes: nil, awakenings: nil,
            stages: [:], segments: []
        )
        #expect(!SleepHypnogramScreen.drawsTimeline(empty))
    }
}
