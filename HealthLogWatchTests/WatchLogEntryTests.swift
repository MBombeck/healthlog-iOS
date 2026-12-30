import Foundation
import Testing

/// **#371 — controls and links lead to the right entry, the crown stands
/// near the last weight, and no shortcut can save a number nobody set.**
@Suite("Watch log entry (#371)")
struct WatchLogEntryTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// 2026-12-23.
    private static func at(_ hour: Int, _ minute: Int = 0) -> Date {
        Date(timeIntervalSince1970: 1_797_984_000 + TimeInterval(hour * 3600 + minute * 60))
    }

    // MARK: - Ways in

    @Test("every place has a link that leads back to it")
    func linksRoundTrip() {
        let kinds: [WatchMeasurementKind?] = [nil] + WatchMeasurementKind.allCases
        for route in [.medications, .mood] + kinds.map(WatchRoute.measure) {
            #expect(route.url.flatMap(WatchRoute.init(url:)) == route)
        }
    }

    @Test("the links of widgets already on a face still work, and an unknown kind opens the list")
    func olderLinks() throws {
        func route(_ link: String) throws -> WatchRoute? {
            try WatchRoute(url: #require(URL(string: link)))
        }
        #expect(try route("healthlog://medications") == .medications)
        #expect(try route("healthlog://measure") == .measure(nil))
        #expect(try route("healthlog://measurement") == .measure(nil))
        #expect(try route("healthlog://measure?kind=steps") == .measure(nil))
        #expect(try route("healthlog://settings") == nil)
    }

    @Test("each choice of the Log control opens its own page")
    @MainActor
    func controlChoices() async throws {
        #expect(WatchLogChoice.allCases.first == .bloodPressure)
        #expect(Set(WatchLogChoice.allCases.compactMap(\.kind)) == Set(WatchMeasurementKind.allCases))
        #expect(OpenWatchLogIntent().target == .bloodPressure, "works without a choice")
        for choice in WatchLogChoice.allCases {
            let navigator = WatchNavigator.shared
            navigator.tab = .medications
            navigator.entries = []
            _ = try await OpenWatchLogIntent(target: choice).perform()
            #expect(navigator.tab == (choice == .mood ? .mood : .measure))
            #expect(navigator.entries.map(\.kind) == (choice.kind.map { [$0] } ?? []))
        }
        _ = try await OpenWatchMedicationsIntent().perform()
        #expect(WatchNavigator.shared.tab == .medications)
    }

    @Test("a second press keeps the open entry, a later one or another kind starts over")
    @MainActor
    func openEntryIsKeptForAWhile() {
        let navigator = WatchNavigator()
        navigator.open(.measure(.bloodPressure), at: Self.at(8))
        let first = navigator.entries
        navigator.open(.measure(.bloodPressure), at: Self.at(8, 5))
        #expect(navigator.entries == first)
        navigator.open(.measure(nil), at: Self.at(8, 5))
        #expect(navigator.entries == first)

        navigator.open(.measure(.weight), at: Self.at(8, 5))
        #expect(navigator.entries == [WatchEntryVisit(kind: .weight, openedAt: Self.at(8, 5))])
        navigator.open(.measure(.weight), at: Self.at(20))
        #expect(navigator.entries == [WatchEntryVisit(kind: .weight, openedAt: Self.at(20))], "the morning's number is not the evening's")
        navigator.open(.measure(.weight), at: Self.at(19))
        #expect(navigator.entries.first?.openedAt == Self.at(19), "a clock set back starts over too")
    }

    /// The Log page with a number dialled at 8:06 in an entry opened at 8:00.
    @MainActor
    private func dialledInTheMorning() -> WatchNavigator {
        let navigator = WatchNavigator()
        navigator.openEntry(.bloodPressure, at: Self.at(8))
        navigator.entryWasDialled(at: Self.at(8, 6))
        return navigator
    }

    @Test("no way into the app leads back to a number dialled hours ago", arguments: [
        WatchRoute.measure(nil), .measure(.bloodPressure), .medications, .mood
    ])
    @MainActor
    func oldNumberIsClosed(route: WatchRoute) {
        let soon = dialledInTheMorning()
        let entry = soon.entries
        soon.open(route, at: Self.at(8, 11))
        #expect(soon.entries == entry, "counted from the last turn of the crown, not from the start")

        let later = dialledInTheMorning()
        later.open(route, at: Self.at(20))
        #expect(later.entries == (route == .measure(.bloodPressure) ? [WatchEntryVisit(kind: .bloodPressure, openedAt: Self.at(20))] : []))
    }

    @Test("coming back by the app icon closes an old number and keeps a fresh or an empty entry")
    @MainActor
    func returning() {
        let navigator = dialledInTheMorning()
        let entry = navigator.entries
        navigator.returned(at: Self.at(8, 11))
        #expect(navigator.entries == entry)
        navigator.returned(at: Self.at(20))
        #expect(navigator.entries.isEmpty)

        navigator.openEntry(.bloodPressure, at: Self.at(20))
        navigator.returned(at: Self.at(20, 30))
        #expect(navigator.entries.map(\.kind) == [.bloodPressure], "the last entry's number does not count for this one")
        navigator.returned(at: Self.at(8))
        #expect(navigator.entries.count == 1)
    }

    // MARK: - The last reading

    private func snapshot(
        _ kind: WatchMeasurementKind, _ text: String, _ unit: String, trend: [WatchReading.Point], recordedAt: Date = at(7)
    ) -> WatchSnapshot {
        let latest = WatchSnapshot.LatestMeasurement(
            kindRaw: kind.rawValue, title: "", formattedValue: text, unit: unit, symbol: "", recordedAt: recordedAt
        )
        return WatchSnapshot(
            doses: [], scheduledCount: 0, takenCount: 0, recentMoodScore: nil, signedIn: true, generatedAt: Self.at(8),
            extras: WatchSnapshotExtras(readings: [WatchReading(latest: latest, trend: trend)])
        )
    }

    private func weightStart(_ kilograms: Double, _ unit: WatchWeightUnit) -> Double {
        let snap = snapshot(.weight, "x", unit.suffix, trend: [.init(at: Self.at(7), value: kilograms)])
        return WatchEntryUnits(weight: unit).start(of: .weight, last: snap.lastReading(of: .weight))
    }

    @Test("weight starts at the last one, in the unit it is entered in")
    func weightStartsAtLast() {
        #expect(weightStart(95, .kg) == 95)
        #expect(weightStart(82.44, .kg) == 82.4)
        #expect(weightStart(95, .lb) == 209.4)
    }

    @Test("without a usable last weight the crown starts where it always did")
    func weightWithoutLast() {
        let units = WatchEntryUnits()
        #expect(units.start(of: .weight, last: nil) == 70)
        #expect(weightStart(7, .kg) == 70)
        #expect(weightStart(.nan, .kg) == 70)
        // The phone sent only the text, or the line ends with another reading.
        for trend in [[], [WatchReading.Point(at: Self.at(6), value: 95)]] {
            let last = snapshot(.weight, "95", "kg", trend: trend).lastReading(of: .weight)
            #expect(last?.valueText == "95")
            #expect(units.start(of: .weight, last: last) == 70)
        }
    }

    @Test("blood pressure, glucose and pulse never start at the last reading")
    func otherKindsKeepTheirStart() {
        let units = WatchEntryUnits()
        for kind in WatchMeasurementKind.allCases where kind != .weight {
            let last = snapshot(kind, "99", "", trend: [.init(at: Self.at(7), value: 99)]).lastReading(of: kind)
            #expect(last != nil)
            #expect(units.start(of: kind, last: last) == units.start(of: kind, last: nil))
        }
    }

    @Test("the last weight is no reading until the crown moved, and can then be confirmed as it was")
    func lastWeightIsNotEntered() {
        for unit in [WatchWeightUnit.kg, .lb] {
            let start = weightStart(82.4, unit)
            var dial = WatchDialledValue(start: start, step: unit.entryStep)
            dial.dial(start)
            dial.dial(start + 0.04)
            #expect(dial.value == nil, "the system writes the resting value back")
            dial.dial(start + 0.1)
            dial.dial(start)
            #expect(dial.value == start)
        }
    }

    @Test("no step of a blood pressure can be left or saved before its number was dialled")
    func pressureNeedsItsNumbers() {
        var entry = WatchBloodPressureEntry(unit: .mmHg)
        for _ in 0 ..< 3 {
            entry.advance()
        }
        #expect(entry.stage == .systolic)
        #expect(!entry.canAdvance)
        #expect(entry.action(withPulse: false, at: Self.at(8)) == nil)
        entry.dial(128, in: .systolic)
        // Two double taps in a row: the second finds an empty diastolic.
        entry.advance()
        entry.advance()
        #expect(entry.stage == .diastolic)
        #expect(entry.action(withPulse: false, at: Self.at(8)) == nil)
    }

    @Test("a double tap never saves a blood pressure on an empty pulse step")
    func gestureStopsAtTheEmptyPulse() {
        var entry = WatchBloodPressureEntry(unit: .mmHg)
        #expect(!entry.gestureMayConfirm)
        entry.dial(128, in: .systolic)
        #expect(entry.gestureMayConfirm)
        entry.advance()
        #expect(!entry.gestureMayConfirm)
        entry.dial(135, in: .diastolic)
        #expect(!entry.gestureMayConfirm, "systolic must be higher")
        entry.dial(82, in: .diastolic)
        #expect(entry.gestureMayConfirm)
        // Double tap twice: the first goes on, the second finds no pulse.
        entry.advance()
        #expect(entry.stage == .pulse)
        #expect(!entry.gestureMayConfirm)
        #expect(entry.action(withPulse: false, at: Self.at(8)) != nil, "a tap still saves it without the pulse")
        entry.dial(66, in: .pulse)
        #expect(entry.gestureMayConfirm)
    }

    // MARK: - What the wrist sent itself

    private func sent(
        _ kind: WatchMeasurementKind, _ value: Double, _ secondary: Double? = nil, pulse: Double? = nil, at: Date
    ) -> WatchAction {
        WatchAction(kind: .logMeasurement(kind: kind, value: value, secondary: secondary, at: at, pulse: pulse))
    }

    @Test("a reading just sent from the wrist is the last one, before the phone knows it")
    func ownReadingIsTheLast() {
        let units = WatchEntryUnits()
        let phone = snapshot(.bloodPressure, "128/82", "mmHg", trend: [], recordedAt: Self.at(7))
        var log = WatchMeasurementLog()
        log.record(sent(.bloodPressure, 134, 85, pulse: 66, at: Self.at(9)))
        func last(_ kind: WatchMeasurementKind) -> WatchLastReading? {
            phone.lastReading(of: kind, sent: log, units: units, at: Self.at(9, 1))
        }
        #expect(last(.bloodPressure)?.valueText == "134/85")
        #expect(last(.bloodPressure)?.recordedAt == Self.at(9))
        #expect(last(.pulse)?.valueText == "66", "the pulse of the pair is a reading too")
        #expect(last(.weight) == nil)
        // Another kind settles the list's row, not what was last measured.
        log.resolve(WatchAck(id: log.entries[0].id, outcome: .queued, at: Self.at(9, 1)))
        log.record(sent(.glucose, 101, at: Self.at(9, 1)))
        #expect(last(.bloodPressure)?.valueText == "134/85")
        #expect(log.visible(at: Self.at(9, 1)).count == 1)
    }

    @Test("a newer reading of the phone wins, and one that was not saved is none")
    func phoneWinsOrNothingWasSaved() {
        let phone = snapshot(.weight, "82,4", "kg", trend: [], recordedAt: Self.at(12))
        var log = WatchMeasurementLog()
        log.record(sent(.weight, 80, at: Self.at(9)))
        #expect(phone.lastReading(of: .weight, sent: log, units: .init(), at: Self.at(13))?.valueText == "82,4")

        let failed = sent(.weight, 90, at: Self.at(13))
        log.record(failed)
        log.resolve(WatchAck(id: failed.id, outcome: .failed, at: Self.at(13)))
        #expect(phone.lastReading(of: .weight, sent: log, units: .init(), at: Self.at(13))?.valueText == "82,4")
    }

    @Test("a saved reading counts until the phone's data is newer than its answer")
    func savedUntilThePhoneKnows() {
        // `snapshot` is from 8:00.
        let phone = snapshot(.weight, "95", "kg", trend: [], recordedAt: Self.at(6))
        func last(savedAt: Date, now: Date) -> String? {
            var log = WatchMeasurementLog()
            let action = sent(.weight, 80, at: Self.at(7))
            log.record(action)
            log.resolve(WatchAck(id: action.id, outcome: .saved, at: savedAt))
            return phone.lastReading(of: .weight, sent: log, units: .init(), at: now)?.recordedAt == Self.at(7) ? "wrist" : "phone"
        }
        #expect(last(savedAt: Self.at(9), now: Self.at(11)) == "wrist")
        #expect(last(savedAt: Self.at(7), now: Self.at(7, 5)) == "wrist", "the list says Saved")
        #expect(last(savedAt: Self.at(7), now: Self.at(11)) == "phone", "deleted on the phone since")
    }

    @Test("the crown starts at a weight just sent from the wrist")
    func weightStartsAtOwnReading() {
        for unit in [WatchWeightUnit.kg, .lb] {
            let units = WatchEntryUnits(weight: unit)
            var log = WatchMeasurementLog()
            log.record(WatchAction(kind: units.action(kind: .weight, dialled: 91.5, at: Self.at(9))))
            let phone = snapshot(.weight, "95", "kg", trend: [.init(at: Self.at(7), value: 95)])
            let last = phone.lastReading(of: .weight, sent: log, units: units, at: Self.at(9))
            #expect(units.start(of: .weight, last: last) == 91.5)
        }
    }

    @Test("the unit is named only when the reading has another one than the entry")
    func unitOnlyWhenDifferent() {
        let last = snapshot(.bloodPressure, "128/82", "mmHg", trend: []).lastReading(of: .bloodPressure)
        #expect(last?.text(enteredIn: "mmHg") == "128/82")
        #expect(last?.text(enteredIn: "kPa") == "128/82 mmHg")
    }

    @Test("an older phone's one reading counts for its own kind only")
    func olderPhone() {
        let snap = WatchSnapshot(
            doses: [], scheduledCount: 0, takenCount: 0, recentMoodScore: nil, signedIn: true,
            latestMeasurement: .init(kindRaw: "weight", title: "", formattedValue: "95", unit: "kg", symbol: "", recordedAt: Self.at(7)),
            generatedAt: Self.at(8)
        )
        #expect(snap.lastReading(of: .weight)?.valueText == "95")
        #expect(snap.lastReading(of: .bloodPressure) == nil)
    }

    // MARK: - Double tap on the medication page

    private func dose(_ id: String, _ hour: Int) -> WatchSnapshot.Dose {
        WatchSnapshot.Dose(
            id: id, medicationName: "Lisinopril", doseText: "", scheduledAt: Self.at(hour), isTaken: false, isActionable: true,
            isInjection: false
        )
    }

    @Test("a double tap asks about the dose the widget names, not about a missed one above it")
    func gestureFollowsTheWidget() {
        let doses = [dose("d8", 8), dose("d20", 20)]
        let snap = WatchSnapshot(
            doses: doses, scheduledCount: 2, takenCount: 0, recentMoodScore: nil, signedIn: true, generatedAt: Self.at(19)
        )
        func asked(_ open: [WatchSnapshot.Dose], at now: Date) -> String? {
            snap.doseForGesture(among: open, now: now, calendar: Self.calendar, tracker: WatchDoseTracker())?.id
        }
        #expect(asked(doses, at: Self.at(19)) == "d20")
        #expect(asked([doses[0]], at: Self.at(19)) == "d8", "the named one is not in the list: the first open one")
        #expect(asked([], at: Self.at(19)) == nil)
    }
}
