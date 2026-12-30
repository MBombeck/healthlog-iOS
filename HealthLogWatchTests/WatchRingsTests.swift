import Foundation
import Testing

/// Data of one afternoon for the ring and overview widgets (#370).
enum WatchRingsFixture {
    static let calendar = WatchDoseCase.calendar
    static let now = WatchDoseCase.at(14)

    static func words() -> WatchWidgetWords {
        WatchWidgetWords(locale: Locale(identifier: "en_US"), calendar: calendar)
    }

    static func ring(
        _ kind: WidgetRingKind, _ value: String, band: String? = "green", name: String? = nil, fraction: Double = 0.8,
        day: String = "2026-12-23", readDay: String? = "2026-12-23", isStale: Bool = false, isOnHome: Bool? = true
    ) -> WatchRing {
        WatchRing(
            id: kind.rawValue, name: name ?? kind.rawValue, shortName: name ?? kind.rawValue, valueText: value, fraction: fraction,
            band: band, day: day, isStale: isStale, isOnHome: isOnHome, readDay: readDay
        )
    }

    static func reading(_ kind: String, _ value: String, unit: String = "", daysAgo: Double = 0) -> WatchSnapshot.LatestMeasurement {
        .init(
            kindRaw: kind, title: kind, formattedValue: value, unit: unit, symbol: "heart",
            recordedAt: now.addingTimeInterval(-daysAgo * 86400 - 3600)
        )
    }

    static func snapshot(
        doses: [WatchSnapshot.Dose] = [WatchDoseCase.dose("Lisinopril", 8, .taken), WatchDoseCase.dose("Metoprolol", 20)],
        score: WatchSnapshot.HealthScoreGlance? = .init(score: 82, band: "green", asOf: now),
        latest: WatchSnapshot.LatestMeasurement? = reading("bloodPressure", "128/82", unit: "mmHg"),
        rings: [WatchRing]? = nil,
        readings: [WatchReading]? = nil,
        off: [String]? = nil,
        mood: Int? = nil,
        at generatedAt: Date = now
    ) -> WatchSnapshot {
        WatchSnapshot(
            doses: doses, scheduledCount: doses.count, takenCount: doses.count(where: \.isTaken), recentMoodScore: mood,
            signedIn: true, healthScore: score, latestMeasurement: latest, generatedAt: generatedAt, dosesAsOf: generatedAt,
            ownerHash: "a", extras: WatchSnapshotExtras(readings: readings, rings: rings, disabledModules: off)
        )
    }

    static func frame(
        _ snapshot: WatchSnapshot, at date: Date = now, tracker: WatchDoseTracker = WatchDoseTracker()
    ) -> WatchDoseFrame {
        snapshot.doseFrame(at: date, calendar: calendar, tracker: tracker)
    }

    static func item(_ kind: WidgetRingKind, _ snapshot: WatchSnapshot, at date: Date = now) -> WidgetRingItem {
        WatchRingBoard.item(kind, snapshot: snapshot, frame: frame(snapshot, at: date), words: words())
    }
}

/// **"My rings" on the Watch (#370)**: which rings, and what each says.
@Suite("Watch rings widget (#370)")
struct WatchRingsTests {
    private typealias Fixture = WatchRingsFixture
    private static let four = [
        Fixture.ring(.sleep, "74", band: "yellow"), Fixture.ring(.health, "82"), Fixture.ring(.readiness, "81"),
        Fixture.ring(.recovery, "63", isOnHome: false)
    ]

    @Test("a widget nobody set up shows the health score, the rectangle the first three rings of Home")
    func defaults() {
        let snap = Fixture.snapshot(rings: Self.four)
        #expect(WatchRingBoard.kinds(chosen: [], isRectangle: false, snapshot: snap) == [.health])
        #expect(WatchRingBoard.kinds(chosen: [], isRectangle: true, snapshot: snap) == [.sleep, .health, .readiness])
        #expect(WatchRingBoard.offered(snap) == [.health, .sleep, .readiness, .recovery])
        // A server without the Home rings, and an older phone.
        #expect(WatchRingBoard.offered(Fixture.snapshot()) == [.health])
        #expect(WatchRingBoard.kinds(chosen: [], isRectangle: true, snapshot: Fixture.snapshot()) == [.health])
        #expect(WatchRingBoard.kinds(chosen: [], isRectangle: true, snapshot: .placeholder) == [.health])
    }

    @Test("a ring beside Home is offered and never a default; the cycle is only ever picked")
    func neverSuggested() {
        let two = Fixture.snapshot(rings: [
            Fixture.ring(.cycle, "12"),
            Fixture.ring(.sleep, "74"),
            Fixture.ring(.recovery, "63", isOnHome: false)
        ])
        #expect(WatchRingBoard.homeRings(two) == [.sleep])
        #expect(WatchRingBoard.offered(two).contains(.cycle))
        #expect(!WatchRingBoard.offered(Fixture.snapshot(rings: Self.four)).contains(.cycle))
        #expect(WatchRingBoard.kinds(chosen: ["CYCLE"], isRectangle: false, snapshot: two) == [.cycle])
        #expect(!WatchRingBoard.offered(two).contains(.steps))
    }

    @Test("a choice stays while its data is away, once each, without a module that is off")
    func choice() {
        let snap = Fixture.snapshot(off: ["sleep"])
        #expect(WatchRingBoard.kinds(chosen: ["READINESS", "READINESS", "HEALTH_SCORE"], isRectangle: true, snapshot: snap) == [
            .readiness,
            .health
        ])
        #expect(WatchRingBoard.kinds(chosen: ["SLEEP_SCORE", "RECOVERY_SCORE"], isRectangle: true, snapshot: snap) == [.recovery])
        #expect(WatchRingBoard.kinds(chosen: ["SLEEP_SCORE"], isRectangle: false, snapshot: snap) == [.health])
        #expect(Fixture.item(.readiness, snap).value == nil)
        #expect(WatchRingBoard.kinds(chosen: ["A_LATER_RING"], isRectangle: false, snapshot: snap) == [.health])
    }

    @Test("number, fill and band are the server's; an old number stays, neutral and with its day")
    func oldNumber() {
        let snap = Fixture.snapshot(rings: Self.four)
        let today = Fixture.item(.sleep, snap)
        #expect(today.value == "74" && today.fraction == 0.8 && today.tone == .band(.fair) && today.note == nil)
        for kind in [WidgetRingKind.sleep, .health] {
            let tomorrow = Fixture.item(kind, snap, at: Fixture.now.addingTimeInterval(86400))
            #expect(tomorrow.value != nil && tomorrow.fraction > 0)
            #expect(tomorrow.tone == .neutral && tomorrow.bandSymbol == nil)
            #expect(tomorrow.note == "Wed" && tomorrow.detail == "Wed")
        }
    }

    @Test("a score of today may rest on the days before; one the phone has not read again is old")
    func readDay() {
        let snap = Fixture.snapshot(rings: [
            Fixture.ring(.readiness, "81", day: "2026-12-21"), Fixture.ring(.recovery, "63", day: "2026-12-21", readDay: "2026-12-22")
        ])
        #expect(Fixture.item(.readiness, snap).note == nil)
        #expect(Fixture.item(.recovery, snap).note == "Mon")
    }

    @Test("a score the server took away for today shows no number and says why")
    func staleOnServer() {
        let snap = Fixture.snapshot(rings: [Fixture.ring(.readiness, "—", band: nil, fraction: 0, day: "2026-12-21", isStale: true)])
        let item = Fixture.item(.readiness, snap)
        #expect(item.value == nil && item.fraction == 0 && item.tone == .notToday)
        #expect(item.detail == Fixture.words().notToday)
        #expect(Fixture.item(.sleep, snap).tone == .empty)
    }

    @Test("the ring of the medications closes for a finished day only", arguments: WatchDoseCase.all)
    func medicationRing(item: WatchDoseCase) {
        // The server counts the same doses and calls the day good. Neither
        // count has the open dose of the evening before.
        let snap = Fixture.snapshot(rings: [Fixture.ring(.medications, item.count, band: "green", fraction: 1)])
        let words = Fixture.words()
        let ring = WatchRingBoard.item(.medications, snapshot: snap, frame: item.frame, words: words)
        let round = WatchRingBoard.content(.medications, snapshot: snap, frame: item.frame, words: words)
        #expect(ring.value == (item.count.isEmpty ? nil : item.count) && round.value == item.count)
        #expect(ring.symbol == round.symbol && ring.bandSymbol == nil && round.bandSymbol == nil)
        #expect((ring.symbol == "checkmark.circle") == item.isDone)
        #expect((ring.detail == words.allDone) == item.isDone)
        #expect(ring.detail == WatchWidgetContent.dose(item.frame, words: words).inline)
        #expect(ring.isDetailPrivate == (item.named != nil), "a name is private")
        guard !item.isDone else {
            #expect((ring.tone == .band(.good)) == (ring.value != nil))
            return
        }
        #expect(ring.fraction < 1 && round.fraction < 1)
        #expect(ring.tone.band == nil && round.tone == nil)
        // A tap that is not through says so, whatever dose comes after it.
        if item.frame.isUnsure { #expect(ring.symbol == "exclamationmark.arrow.circlepath" && ring.spoken.full.contains(words.openPhone)) }
        if item.frame.isSending { #expect(ring.spoken.full.contains(words.sending)) }
    }

    @Test("the server colours a finished day only while it counts the same doses")
    func medicationBand() {
        let done = [WatchDoseCase.dose("Lisinopril", 8, .taken), WatchDoseCase.dose("Metoprolol", 9, .skipped)]
        func tone(_ value: String) -> HLScoreRingTone {
            Fixture.item(.medications, Fixture.snapshot(doses: done, rings: [Fixture.ring(.medications, value, band: "yellow")])).tone
        }
        #expect(tone("1/2") == .band(.fair))
        #expect(tone("2/2") == .neutral)
    }

    @Test("a payload of an older phone still reads, and the new fields travel")
    func wire() throws {
        let snap = Fixture.snapshot(rings: [Fixture.ring(.sleep, "74", isOnHome: false)])
        let back = try #require(WatchTransport.decodeSnapshot(WatchTransport.encode(snapshot: snap)))
        #expect(back.extras?.rings == snap.extras?.rings)
        let old = #"{"id":"SLEEP_SCORE","name":"Sleep","shortName":"Sleep","valueText":"74","fraction":0.74,"isStale":false,"day":"2026-12-22"}"#
        let ring = try JSONDecoder().decode(WatchRing.self, from: Data(old.utf8))
        #expect(ring.isOnHome == nil && ring.readDay == nil)
        #expect(Fixture.item(.sleep, Fixture.snapshot(rings: [ring])).note == "Tue")
    }
}
