import Foundation
@testable import HealthLog
import Testing

/// **Watch-face complication glance mapping.**
///
/// The complications (`HealthScoreComplication`, `LatestMeasurementComplication`,
/// and the next-dose ring) read plain-data glances off the `WatchSnapshot`, so
/// the snapshot → glance map is unit-testable without a WidgetKit host. Mirrors
/// the `WatchSnapshotBuilder` test discipline (pure, no store / network).
@Suite("WatchComplicationGlance")
struct WatchComplicationGlanceTests {
    private let cal = Calendar(identifier: .gregorian)
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func score(_ value: Int, band: HealthScoreBand?) -> HealthScore {
        HealthScore(score: value, band: band, delta: nil)
    }

    private func weight(_ kg: Double) -> HealthLog.Measurement {
        HealthLog.Measurement(
            id: UUID().uuidString,
            kind: .weight,
            recordedAt: now,
            value: .scalar(kg),
            source: .manual
        )
    }

    /// Locale-robust 1-decimal expectation matching the descriptor formatter
    /// (`.number.precision(.fractionLength(1))`) — the simulator locale may use
    /// a comma decimal separator, so a hardcoded period would falsely fail.
    private func oneDecimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    // MARK: - Health-score glance

    @Test("Score glance mirrors the server value + band verbatim")
    func scoreGlanceMirrors() {
        let glance = WatchSnapshot.HealthScoreGlance.make(from: score(82, band: .green))
        #expect(glance?.score == 82)
        #expect(glance?.band == "green")
        // 82/100 ring fraction.
        #expect(glance?.fraction == 0.82)
    }

    @Test("Score clamps to 0…100 and the fraction stays in 0…1")
    func scoreClamps() {
        let high = WatchSnapshot.HealthScoreGlance(score: 240, band: nil)
        #expect(high.score == 100)
        #expect(high.fraction == 1.0)

        let low = WatchSnapshot.HealthScoreGlance(score: -30, band: nil)
        #expect(low.score == 0)
        #expect(low.fraction == 0.0)
    }

    @Test("Absent score → nil glance (complication shows em-dash placeholder)")
    func scoreAbsent() {
        #expect(WatchSnapshot.HealthScoreGlance.make(from: nil) == nil)
    }

    @Test("Band signal is the server band; without one it stays neutral (#115 B7)")
    func bandSignalResolves() {
        // Server band wins.
        #expect(WatchSnapshot.HealthScoreGlance(score: 10, band: "green").signalBand == "green")
        #expect(WatchSnapshot.HealthScoreGlance(score: 90, band: "yellow").signalBand == "yellow")
        #expect(WatchSnapshot.HealthScoreGlance(score: 90, band: "red").signalBand == "red")
        // No band / unknown band → neutral, no ≥70/≥40 threshold verdict.
        #expect(WatchSnapshot.HealthScoreGlance(score: 70, band: nil).signalBand == nil)
        #expect(WatchSnapshot.HealthScoreGlance(score: 12, band: nil).signalBand == nil)
        #expect(WatchSnapshot.HealthScoreGlance(score: 90, band: "chartreuse").signalBand == nil)
    }

    // MARK: - Latest-measurement glance

    @Test("Latest-measurement glance carries title / value / unit / symbol")
    func measurementGlanceMaps() {
        let glance = WatchSnapshot.LatestMeasurement.make(from: weight(72.4))
        #expect(glance?.kindRaw == "weight")
        #expect(glance?.formattedValue == oneDecimal(72.4))
        #expect(glance?.unit == "kg")
        #expect(glance?.symbol.isEmpty == false)
        #expect(glance?.recordedAt == now)
    }

    @Test("Blood-pressure folds the systolic/diastolic pair into one value string")
    func measurementBloodPressure() {
        let bp = HealthLog.Measurement(
            id: "m-bp",
            kind: .bloodPressure,
            recordedAt: now,
            value: .bloodPressure(systolic: 128, diastolic: 82),
            source: .manual
        )
        let glance = WatchSnapshot.LatestMeasurement.make(from: bp)
        #expect(glance?.formattedValue == "128/82")
        #expect(glance?.unit == "mmHg")
    }

    @Test("Non-finite reading formats to an em-dash, not NaN")
    func measurementNonFinite() {
        let glance = WatchSnapshot.LatestMeasurement.make(from: weight(.nan))
        #expect(glance?.formattedValue == "—")
    }

    @Test("Absent measurement → nil glance")
    func measurementAbsent() {
        #expect(WatchSnapshot.LatestMeasurement.make(from: nil) == nil)
    }

    // MARK: - Builder folds the glances into the snapshot

    @Test("Builder folds the score + measurement glances into the snapshot")
    func builderFoldsGlances() {
        let snap = WatchSnapshot.make(
            medications: [],
            derivedIntakes: [],
            recentMoods: [],
            signedIn: true,
            healthScore: WatchSnapshot.HealthScoreGlance(score: 64, band: "yellow"),
            latestMeasurement: WatchSnapshot.LatestMeasurement.make(from: weight(70.1)),
            now: now,
            calendar: cal
        )
        #expect(snap.healthScore?.score == 64)
        #expect(snap.healthScore?.band == "yellow")
        #expect(snap.latestMeasurement?.formattedValue == oneDecimal(70.1))
    }

    @Test("Snapshot without glances leaves them nil (complications show placeholders)")
    func builderNilGlances() {
        let snap = WatchSnapshot.make(
            medications: [],
            derivedIntakes: [],
            recentMoods: [],
            signedIn: false,
            now: now,
            calendar: cal
        )
        #expect(snap.healthScore == nil)
        #expect(snap.latestMeasurement == nil)
    }

    // MARK: - Wire compat

    @Test("Glances survive an encode → decode round-trip")
    func glanceRoundTrip() throws {
        let snap = WatchSnapshot.make(
            medications: [],
            derivedIntakes: [],
            recentMoods: [],
            signedIn: true,
            healthScore: WatchSnapshot.HealthScoreGlance(score: 77, band: "green"),
            latestMeasurement: WatchSnapshot.LatestMeasurement.make(from: weight(81.5)),
            now: now,
            calendar: cal
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WatchSnapshot.self, from: encoder.encode(snap))
        #expect(decoded.healthScore?.score == 77)
        #expect(decoded.healthScore?.band == "green")
        #expect(decoded.latestMeasurement?.formattedValue == oneDecimal(81.5))
    }

    @Test("An old blob without the glance fields tolerant-decodes to nil glances")
    func legacyDecodeNilGlances() throws {
        let legacyJSON = """
        {
          "doses": [],
          "scheduledCount": 0,
          "takenCount": 0,
          "signedIn": true,
          "generatedAt": "2023-11-14T22:13:20Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snap = try decoder.decode(WatchSnapshot.self, from: Data(legacyJSON.utf8))
        #expect(snap.healthScore == nil)
        #expect(snap.latestMeasurement == nil)
    }

    // MARK: - Deep-link routing (watch-side tab resolution)

    @Test("Deep links resolve to the matching watch tab")
    func deepLinkRouting() throws {
        func target(_ host: String) throws -> WatchDeepLinkTarget? {
            try WatchDeepLinkTarget(url: #require(URL(string: "healthlog://\(host)")))
        }
        #expect(try target("medications") == .medications)
        #expect(try target("nextDose") == .medications)
        #expect(try target("healthScore") == .medications)
        #expect(try target("measure") == .measure)
        #expect(try target("mood") == .mood)
        #expect(try target("unknown") == nil)
    }

    // MARK: - H2: trust in a due dose (the phone widget's rule)

    private func dose(_ id: String, at: Date, taken: Bool = false) -> WatchSnapshot.Dose {
        WatchSnapshot.Dose(
            id: id, medicationName: "Med", doseText: "", scheduledAt: at,
            isTaken: taken, isActionable: !taken, isInjection: false
        )
    }

    private func doses(asOf: Date?, _ doses: [WatchSnapshot.Dose]) -> WatchSnapshot {
        WatchSnapshot(
            doses: doses, scheduledCount: doses.count, takenCount: 0, recentMoodScore: nil, signedIn: true,
            generatedAt: now, dosesAsOf: asOf
        )
    }

    @Test("H2: a dose due at 08:00 from a state of 05:30 is not named as next at 08:30")
    func untrustedDueDoseIsNotNext() {
        let eight = now
        let snap = doses(asOf: eight.addingTimeInterval(-150 * 60), [dose("d8", at: eight)])
        #expect(snap.isDoseStateUntrusted(for: snap.doses[0], now: eight.addingTimeInterval(30 * 60)))
        #expect(snap.nextOpenDose(now: eight.addingTimeInterval(30 * 60)) == nil)
        // Before its time it is still the next dose.
        #expect(snap.nextOpenDose(now: eight.addingTimeInterval(-60))?.id == "d8")
    }

    @Test("a due dose of unknown state is reported, so the face never says all done for it")
    func untrustedDueDoseIsReported() {
        let twenty = now
        let stale = doses(asOf: twenty.addingTimeInterval(-8 * 3600), [dose("d20", at: twenty)])
        #expect(!stale.hasUntrustedDueDose(now: twenty.addingTimeInterval(-60)))
        #expect(stale.hasUntrustedDueDose(now: twenty))
        #expect(stale.nextOpenDose(now: twenty) == nil)
        // The timeline has an entry at the very time the answer changes.
        #expect(stale.doseMoments(after: twenty.addingTimeInterval(-60)).contains(twenty))

        let taken = doses(asOf: twenty.addingTimeInterval(-8 * 3600), [dose("d20", at: twenty, taken: true)])
        #expect(!taken.hasUntrustedDueDose(now: twenty.addingTimeInterval(60)))
        let recent = doses(asOf: twenty.addingTimeInterval(-3600), [dose("d20", at: twenty)])
        #expect(!recent.hasUntrustedDueDose(now: twenty.addingTimeInterval(60)))
        let olderPhone = doses(asOf: nil, [dose("d20", at: twenty)])
        #expect(!olderPhone.hasUntrustedDueDose(now: twenty.addingTimeInterval(60)))
    }

    @Test("H2: the later dose stays next; a state close enough to the dose is trusted")
    func trustedDosesStay() {
        let eight = now
        let twenty = eight.addingTimeInterval(12 * 3600)
        let stale = doses(asOf: eight.addingTimeInterval(-150 * 60), [dose("d8", at: eight), dose("d20", at: twenty)])
        #expect(stale.nextOpenDose(now: eight.addingTimeInterval(30 * 60))?.id == "d20")
        #expect(Set([eight, twenty]).isSubset(of: stale.doseMoments(after: eight.addingTimeInterval(-60))))

        let recent = doses(asOf: eight.addingTimeInterval(-60 * 60), [dose("d8", at: eight)])
        #expect(recent.nextOpenDose(now: eight.addingTimeInterval(30 * 60))?.id == "d8")
        // An older phone build sends no dose age: as before.
        let older = doses(asOf: nil, [dose("d8", at: eight)])
        #expect(older.nextOpenDose(now: eight.addingTimeInterval(30 * 60))?.id == "d8")
        #expect(!older.isDoseStateUntrusted(for: older.doses[0], now: eight.addingTimeInterval(30 * 60)))
    }

    @Test("H2: the wrist keeps the phone widget's lead")
    func leadMatchesPhoneWidget() {
        #expect(WatchSnapshot.dueDoseMaxLead == WidgetTimelinePolicy.dueSnapshotMaxLead)
    }
}
