import Foundation
import Testing

/// **#365 (F3, F4) — nothing leaves the wrist that nobody measured, and a
/// pound is never a kilogram.**
@Suite("Watch measurement entry (#365)")
struct WatchMeasurementEntryTests {
    private static let at = Date(timeIntervalSince1970: 1_790_000_000)

    private struct Sent {
        let value: Double
        let secondary: Double?
        let pulse: Double?
    }

    private func reading(_ action: WatchActionKind?) -> Sent? {
        guard case let .logMeasurement(_, value, secondary, _, pulse) = action else { return nil }
        return Sent(value: value, secondary: secondary, pulse: pulse)
    }

    private func entry(_ systolic: Double, _ diastolic: Double, unit: WatchBloodPressureUnit = .mmHg) -> WatchBloodPressureEntry {
        var entry = WatchBloodPressureEntry(unit: unit)
        entry.dialReally(systolic)
        entry.advance()
        entry.dialReally(diastolic)
        entry.advance()
        return entry
    }

    // MARK: - Pulse

    @Test("a pulse nobody dialled is never sent, whichever button")
    func noPulseWithoutADial() throws {
        var entry = entry(128, 82)
        #expect(entry.pulse == nil)
        #expect(try #require(reading(entry.action(withPulse: true, at: Self.at))).pulse == nil)
        // The crown writes its resting value back when it takes the focus.
        entry.dial(WatchBloodPressureEntry.pulseStart, in: .pulse)
        entry.dial(70.2, in: .pulse)
        #expect(entry.pulse == nil)
        #expect(try #require(reading(entry.action(withPulse: true, at: Self.at))).pulse == nil)
    }

    @Test("a dialled pulse is sent, a real 70 included, and can be left out")
    func dialledPulse() throws {
        var entry = entry(128, 82)
        entry.dial(71, in: .pulse)
        entry.dial(70, in: .pulse)
        #expect(try #require(reading(entry.action(withPulse: true, at: Self.at))).pulse == 70)
        #expect(try #require(reading(entry.action(withPulse: false, at: Self.at))).pulse == nil)
    }

    // MARK: - P7: nothing nobody dialled

    @Test("a start value is no reading, whatever the crown writes back; dialled back to it, it is")
    func startIsNoReading() {
        for unit in [WatchBloodPressureUnit.mmHg, .kPa] {
            var entry = WatchBloodPressureEntry(unit: unit)
            for stage in [WatchBloodPressureEntry.Stage.systolic, .diastolic] {
                entry.dial(entry.crownValue, in: stage)
                #expect(!entry.canAdvance)
                entry.advance()
                #expect(entry.stage == stage, "an untouched 120/80 goes nowhere")
                entry.dialReally(entry.crownValue)
                #expect(entry.canAdvance)
                entry.advance()
            }
            #expect(entry.stage == .pulse)
        }
        for (start, step) in [(70.0, 0.1), (154.0, 0.1), (5.5, 0.1), (100.0, 1.0)] {
            var single = WatchDialledValue(start: start, step: step)
            single.dial(start)
            single.dial(start + step * 0.3)
            #expect(single.value == nil)
            #expect(single.crownValue == start)
            single.dial(start + step)
            single.dial(start)
            #expect(single.value == start, "a real 70 counts once it was dialled")
        }
    }

    @Test("P9: a crown still turning at Next changes nothing in the next step")
    func lateTurnStaysInItsStep() {
        var entry = WatchBloodPressureEntry(unit: .mmHg)
        entry.dial(128, in: .systolic)
        entry.advance()
        entry.dial(130, in: .systolic)
        #expect(entry.diastolic == nil)
        #expect(entry.systolic == 128, "what was on screen at the tap")
        entry.dial(82, in: .diastolic)
        entry.advance()
        entry.dial(83, in: .diastolic)
        #expect(entry.pulse == nil)
        #expect(entry.pairText() == "128/82")
    }

    // MARK: - The pair

    @Test("systolic at or below diastolic goes no further and is not sent", arguments: [(80.0, 80.0), (80.0, 90.0), (90.0, 90.4)])
    func implausiblePairStops(systolic: Double, diastolic: Double) {
        let entry = entry(systolic, diastolic)
        #expect(entry.isImplausible)
        #expect(!entry.canAdvance)
        #expect(entry.stage == .diastolic)
        #expect(entry.action(withPulse: false, at: Self.at) == nil)
    }

    @Test("the pair is sent only from the last step, and can be corrected there")
    func pairCanBeCorrected() throws {
        var entry = WatchBloodPressureEntry(unit: .mmHg)
        #expect(entry.action(withPulse: false, at: Self.at) == nil, "120/80 cannot be confirmed unseen")
        entry.dialReally(120)
        entry.advance()
        #expect(entry.action(withPulse: false, at: Self.at) == nil)
        entry.dialReally(80)
        entry.advance()
        #expect(entry.pairText(locale: Locale(identifier: "de_DE")) == "120/80")
        entry.goBack()
        entry.goBack()
        #expect(entry.stage == .systolic)
        entry.dial(135, in: .systolic)
        entry.advance()
        #expect(entry.crownValue == 80, "the other value stays")
        entry.advance()
        #expect(entry.pairText() == "135/80")
        #expect(try #require(reading(entry.action(withPulse: false, at: Self.at))).value == 135)
    }

    // MARK: - Units

    @Test("180 pounds go out as 81.6 kg and read back as 180")
    func poundsRoundTrip() throws {
        let units = WatchEntryUnits(weight: .lb)
        let action = units.action(kind: .weight, dialled: 180, at: Self.at)
        let kg = try #require(reading(action)).value
        #expect(abs(kg - 81.6466) < 0.001)
        #expect(units.readingText(action, locale: Locale(identifier: "en_US")) == "180.0")
        #expect(WatchEntryUnits().readingText(action, locale: Locale(identifier: "de_DE")) == "81,6")
    }

    @Test("every pound and kPa position reads back as dialled")
    func everyStepRoundTrips() throws {
        let units = WatchEntryUnits(weight: .lb, bloodPressure: .kPa)
        let locale = Locale(identifier: "en_US")
        for tenth in stride(from: 440, through: 6600, by: 7) {
            let action = units.action(kind: .weight, dialled: Double(tenth) / 10, at: Self.at)
            #expect(units.readingText(action, locale: locale) == WatchMeasureFormat.displayValue(
                Double(tenth) / 10, step: 0.1, locale: locale
            ))
        }
        for tenth in 80 ... 346 {
            let entry = entry(Double(tenth) / 10, 5.4, unit: .kPa)
            let action = try #require(entry.action(withPulse: false, at: Self.at))
            #expect(units.readingText(action, locale: locale) == entry.pairText(locale: locale))
        }
    }

    @Test("16,0/10,7 kPa go out as mmHg")
    func kPaIsSentAsMmHg() throws {
        let sent = try #require(reading(entry(16, 10.7, unit: .kPa).action(withPulse: false, at: Self.at)))
        #expect(abs(sent.value - 120.01) < 0.01)
        #expect(try abs(#require(sent.secondary) - 80.26) < 0.01)
    }

    @Test("what is stored is what the readout showed, without the crown's float noise")
    func storedIsShown() throws {
        let units = WatchEntryUnits()
        #expect(try #require(reading(units.action(kind: .weight, dialled: 72.40000001, at: Self.at))).value == 72.4)
        #expect(try #require(reading(units.action(kind: .pulse, dialled: 65.6, at: Self.at))).value == 66)
        #expect(WatchMeasureFormat.snapped(5.3, step: 0.1) == 5.3)
        #expect(WatchMeasureFormat.snapped(128.3, step: 1) == 128)
    }

    @Test("the units travel; an older phone or an unknown unit reads as kg and mmHg")
    func unitsOnTheWire() throws {
        let snapshot = WatchSnapshot(
            doses: [], scheduledCount: 0, takenCount: 0, recentMoodScore: nil, signedIn: true,
            weightUnit: .lb, bloodPressureUnit: .kPa, generatedAt: Self.at
        )
        let decoded = try #require(WatchTransport.decodeSnapshot(WatchTransport.encode(snapshot: snapshot)))
        #expect(decoded.entryUnits == WatchEntryUnits(weight: .lb, bloodPressure: .kPa))
        for json in [#"{"signedIn":true}"#, #"{"signedIn":true,"weightUnit":"st","bloodPressureUnit":7}"#] {
            let older = try #require(WatchTransport.decodeSnapshot([WatchTransport.snapshotKey: Data(json.utf8)]))
            #expect(older.entryUnits == WatchEntryUnits())
        }
    }
}

private extension WatchBloodPressureEntry {
    /// Off the start and to `value`, as a hand on the crown does.
    mutating func dialReally(_ value: Double) {
        dial(crownValue + step, in: stage)
        dial(value, in: stage)
    }
}

/// **#365 (F5, F14) — the wrist says what became of a reading, and a
/// retry keeps its time.**
@Suite("Watch measurement log (#365)")
struct WatchMeasurementLogTests {
    private static let at = Date(timeIntervalSince1970: 1_790_000_000)

    private func weight(_ kg: Double, minutes: Double = 0) -> WatchAction {
        WatchAction(
            kind: .logMeasurement(
                kind: .weight, value: kg, secondary: nil, at: Self.at.addingTimeInterval(minutes * 60)
            ),
            ownerHash: "a"
        )
    }

    private func ack(_ action: WatchAction, _ outcome: WatchAckOutcome) -> WatchAck {
        WatchAck(id: action.id, outcome: outcome, at: Self.at)
    }

    @Test("a retry keeps value, account and original time under a new id")
    func retryKeepsTheTime() throws {
        var log = WatchMeasurementLog()
        let first = weight(72)
        log.record(first)
        let tooEarly = log.retry(first.id)
        #expect(tooEarly == nil, "still on its way: a retry could write it twice")
        log.resolve(ack(first, .failed))
        let retried = log.retry(first.id)
        let again = try #require(retried)
        #expect(again.tappedAt == Self.at)
        #expect(again.kind == first.kind)
        #expect(again.ownerHash == "a")
        #expect(again.id != first.id, "the phone answers a known id from memory")
        #expect(log.entries.map(\.id) == [again.id])
        #expect(log.latest?.state == .pending)
        let secondTap = log.retry(first.id)
        #expect(secondTap == nil)
    }

    @Test("a mood sent again keeps its time too")
    func moodKeepsTheTime() {
        let mood = WatchAction(kind: .logMood(score: 2, at: Self.at), ownerHash: "a")
        #expect(mood.resent().tappedAt == Self.at)
        #expect(mood.resent().ownerHash == "a")
        #expect(mood.resent().id != mood.id)
    }

    @Test("a failed reading stays in the list when a newer one is saved")
    func failedStaysVisible() {
        var log = WatchMeasurementLog()
        let first = weight(72)
        let second = weight(73, minutes: 1)
        log.record(first)
        log.record(second)
        #expect(log.visible(at: Self.at).map(\.id) == [second.id])
        log.resolve(ack(first, .failed))
        log.resolve(ack(second, .saved))
        #expect(log.visible(at: Self.at).map(\.state) == [.saved, .failed])
        #expect(log.visible(at: Self.at.addingTimeInterval(3600)).map(\.id) == [first.id])
    }

    @Test("saved later stays until the next reading; foreign answers change nothing")
    func queuedStays() {
        var log = WatchMeasurementLog()
        let first = weight(72)
        log.record(first)
        log.resolve(WatchAck(id: "other", outcome: .failed, at: Self.at))
        #expect(log.latest?.state == .pending)
        log.resolve(ack(first, .queued))
        #expect(log.visible(at: Self.at.addingTimeInterval(3600)).map(\.state) == [.queued])
        let next = weight(73)
        log.record(next)
        #expect(log.entries.map(\.id) == [next.id])
    }

    @Test("signing out or another account ends what the wrist remembers")
    func accountEnds() {
        func snapshot(owner: String?) -> WatchSnapshot {
            WatchSnapshot(
                doses: [], scheduledCount: 0, takenCount: 0, recentMoodScore: nil, signedIn: true,
                generatedAt: Self.at, ownerHash: owner
            )
        }
        #expect(snapshot(owner: "b").endsAccount(of: snapshot(owner: "a")))
        #expect(!snapshot(owner: "a").endsAccount(of: snapshot(owner: "a")))
        #expect(!snapshot(owner: "a").endsAccount(of: .placeholder), "the first snapshot")
        #expect(!snapshot(owner: nil).endsAccount(of: snapshot(owner: "a")), "an older phone build")
        #expect(WatchSnapshot.placeholder.endsAccount(of: snapshot(owner: "a")))
    }
}
