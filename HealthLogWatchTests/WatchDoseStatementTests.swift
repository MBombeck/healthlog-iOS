import Foundation
import SwiftUI
import Testing

/// One situation of the dose complication, built through the real snapshot and
/// the real taps, and what every size has to say about it.
struct WatchDoseCase: Sendable, CustomTestStringConvertible {
    let name: String
    let frame: WatchDoseFrame
    let symbol: String
    /// The large line: the dose's time, or the sentence in its place.
    let headline: @Sendable (WatchWidgetWords) -> String
    /// The small line under it.
    let detail: @Sendable (WatchWidgetWords) -> String?
    /// The number in the ring of a widget set to "taken today".
    let count: String
    var isDone = false

    var testDescription: String {
        name
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return calendar
    }()

    /// Hours from 23 December 2026, 00:00 in Berlin.
    static func at(_ hour: Double) -> Date {
        Date(timeIntervalSince1970: 1_797_980_400 + hour * 3600)
    }

    enum State: CaseIterable, Sendable {
        case open, taken, skipped
    }

    static func dose(
        _ name: String, _ hour: Double, _ state: State = .open, text: String = "5 mg", dayBefore: Bool = false
    ) -> WatchSnapshot.Dose {
        WatchSnapshot.Dose(
            id: "\(name)-\(hour)", medicationName: name, doseText: text, scheduledAt: at(hour), isTaken: state == .taken,
            isActionable: state == .open, isInjection: false, medicationID: name, isFromDayBefore: dayBefore ? true : nil,
            asOf: dayBefore ? at(hour + 0.1) : nil
        )
    }

    /// What the iPhone sends at `hour`: the count leaves out the day before.
    static func snapshot(
        _ doses: [WatchSnapshot.Dose], at hour: Double, dosesAsOf: Double? = nil, extras: WatchSnapshotExtras? = nil
    ) -> WatchSnapshot {
        let today = doses.filter { $0.isFromDayBefore != true }
        return WatchSnapshot(
            doses: doses, scheduledCount: today.count, takenCount: today.count(where: \.isTaken), recentMoodScore: nil,
            signedIn: true, generatedAt: at(hour), dosesAsOf: at(dosesAsOf ?? hour), ownerHash: "a", extras: extras
        )
    }

    static func tapped(
        _ dose: WatchSnapshot.Dose, _ status: WatchIntakeStatus = .taken, at hour: Double, answer: WatchAckOutcome? = nil
    ) -> WatchDoseTracker {
        var tracker = WatchDoseTracker()
        tracker.record(
            doseID: dose.id, actionID: "a1", status: status, at: at(hour), snoozeMinutes: 30, medicationID: dose.medicationID,
            slot: dose.scheduledAt, dose: dose
        )
        if let answer { tracker.resolve(WatchAck(id: "a1", outcome: answer, at: at(hour + 0.01))) }
        return tracker
    }

    private static func frame(_ snapshot: WatchSnapshot, _ hour: Double, _ tracker: WatchDoseTracker = .init()) -> WatchDoseFrame {
        snapshot.doseFrame(at: at(hour), calendar: calendar, tracker: tracker)
    }

    private static func tuesday(_ locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        return formatter.shortStandaloneWeekdaySymbols[2]
    }

    private static let phoneSymbol = "exclamationmark.arrow.circlepath"

    /// The dose the line names.
    var named: WatchSnapshot.Dose? {
        frame.dose ?? frame.remembered?.dose
    }

    /// What the ring of a widget set to the next dose holds: its time, the
    /// count while an earlier dose is open, or the symbol alone, also for a
    /// dose of which only an old state is known.
    func ring(_ words: WatchWidgetWords) -> String {
        frame.dose.map { words.clock($0.scheduledAt) } ?? (frame.glance == .stillOpen ? count : "")
    }

    static let all: [WatchDoseCase] = open + unknown + waiting + done

    private static let open: [WatchDoseCase] = {
        let morning = dose("Lisinopril", 8)
        let evening = dose("Lisinopril", 20)
        let long = dose("Levothyroxin-Natrium", 20, text: "100 µg")
        let late = dose("Lisinopril", -0.5, dayBefore: true)
        let time: @Sendable (Double) -> @Sendable (WatchWidgetWords) -> String = { hour in { $0.clock(at(hour)) } }
        let three = [dose("Lisinopril", 8), dose("Zink", 8), dose("Vitamin D", 8), dose("Lisinopril", 20)]
        return [
            .init(
                name: "three at once", frame: frame(snapshot(three, at: 7), 7.5),
                symbol: "pills.fill", headline: time(8), detail: { $0.taken(0, of: 4) }, count: "0/4"
            ),
            .init(
                name: "dose", frame: frame(snapshot([dose("Lisinopril", 8, .taken), dose("Zink", 9, .taken), evening], at: 14), 14),
                symbol: "pills.fill", headline: time(20), detail: { $0.taken(2, of: 3) }, count: "2/3"
            ),
            .init(
                name: "long name", frame: frame(snapshot([dose("Zink", 8, .taken), long], at: 14), 14),
                symbol: "pills.fill", headline: time(20), detail: { $0.taken(1, of: 2) }, count: "1/2"
            ),
            // The day's count is 2 of 2 and leaves out the dose of last night,
            // so it is not said beside it. A widget set to the count has it.
            .init(
                name: "last night's dose",
                frame: frame(snapshot([late, dose("Zink", 0.1, .taken), dose("Zink", 0.2, .taken)], at: 0.5), 0.5),
                symbol: "pills.fill", headline: { "\(tuesday($0.locale)) \($0.clock(at(-0.5)))" }, detail: { _ in nil },
                count: "2/2"
            ),
            .init(
                name: "still open", frame: frame(snapshot([morning, dose("Zink", 9, .taken)], at: 14), 14),
                symbol: "pills", headline: { $0.stillOpen }, detail: { $0.taken(1, of: 2) }, count: "1/2"
            )
        ]
    }()

    private static let unknown: [WatchDoseCase] = {
        let morning = dose("Lisinopril", 8)
        let last = snapshot([dose("Zink", 8, .taken), dose("Lisinopril", 14)], at: 13.9)
        return [
            // Yesterday's list was finished. That says nothing about today.
            .init(
                name: "yesterday's list", frame: frame(snapshot([dose("Lisinopril", 8, .taken)], at: 21), 25),
                symbol: phoneSymbol, headline: { $0.openPhone }, detail: { _ in nil }, count: ""
            ),
            .init(
                name: "nothing received", frame: frame(.placeholder, 14),
                symbol: phoneSymbol, headline: { $0.openPhone }, detail: { _ in nil }, count: ""
            ),
            .init(
                name: "due, state from long before", frame: frame(snapshot([morning, dose("Zink", 7, .taken)], at: 8, dosesAsOf: 4), 8.1),
                symbol: phoneSymbol, headline: { $0.clock(at(8)) }, detail: { $0.asOf($0.clock(at(4))) }, count: "1/2"
            ),
            .init(
                name: "three due, state from long before",
                frame: frame(snapshot([morning, dose("Zink", 8), dose("Vitamin D", 8)], at: 8, dosesAsOf: 4), 8.1),
                symbol: phoneSymbol, headline: { $0.clock(at(8)) }, detail: { $0.asOf($0.clock(at(4))) }, count: "0/3"
            ),
            .init(
                name: "last tap unanswered", frame: frame(last, 14.5, tapped(dose("Lisinopril", 14), at: 14)),
                symbol: phoneSymbol, headline: { $0.openPhone }, detail: { $0.taken(1, of: 2) }, count: "1/2"
            )
        ]
    }()

    private static let waiting: [WatchDoseCase] = {
        let morning = dose("Lisinopril", 8)
        let two = snapshot([morning, dose("Lisinopril", 20)], at: 7.9)
        let last = snapshot([dose("Zink", 8, .taken), dose("Lisinopril", 14)], at: 13.9)
        return [
            .init(
                name: "sending", frame: frame(last, 14.1, tapped(dose("Lisinopril", 14), at: 14)),
                symbol: "arrow.triangle.2.circlepath", headline: { $0.sending }, detail: { $0.taken(1, of: 2) }, count: "1/2"
            ),
            .init(
                name: "next, one being sent", frame: frame(two, 8.1, tapped(morning, at: 8)),
                symbol: "pills.fill", headline: { $0.clock(at(20)) }, detail: { $0.sending }, count: "0/2"
            ),
            .init(
                name: "next, one unanswered", frame: frame(two, 8.5, tapped(morning, at: 8)),
                symbol: "pills.fill", headline: { $0.clock(at(20)) }, detail: { $0.openPhone }, count: "0/2"
            )
        ]
    }()

    private static let done: [WatchDoseCase] = [
        .init(
            name: "all done", frame: frame(snapshot([dose("Lisinopril", 8, .taken), dose("Zink", 9, .taken)], at: 14), 14),
            symbol: "checkmark.circle", headline: { $0.allDone }, detail: { _ in nil }, count: "2/2", isDone: true
        ),
        .init(
            name: "all done, tomorrow known",
            frame: frame(snapshot(
                [dose("Lisinopril", 8, .taken)], at: 14, extras: .init(upcomingDoses: [dose("Zink", 33), dose("Lisinopril", 32)])
            ), 14),
            symbol: "checkmark.circle", headline: { $0.allDone }, detail: { $0.tomorrow(at(32)) }, count: "1/1", isDone: true
        ),
        .init(
            name: "all done, one skipped", frame: frame(snapshot([dose("Lisinopril", 8, .taken), dose("Zink", 9, .skipped)], at: 14), 14),
            symbol: "checkmark.circle", headline: { $0.allDone }, detail: { _ in nil }, count: "1/2", isDone: true
        ),
        .init(
            name: "nothing planned", frame: frame(snapshot([], at: 14), 14),
            symbol: "calendar", headline: { $0.nothingDue }, detail: { _ in nil }, count: ""
        )
    ]
}

/// What the dose complication says, case by case and in every size (#366).
/// The one rule above all: a dose that is open, unknown, or on its way never
/// reads as done.
@Suite("Watch dose widget: the statement in every size (#366)")
@MainActor
struct WatchDoseStatementTests {
    private final class BundleToken {}

    /// The test bundle carries the widget's catalog; without a host the main
    /// bundle has no words at all.
    private static let words = WatchWidgetWords(
        bundle: Bundle(for: BundleToken.self).path(forResource: "de", ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main,
        locale: Locale(identifier: "de_DE"), calendar: WatchDoseCase.calendar
    )

    /// Every text and symbol one size shows or speaks.
    private static func said(_ frame: WatchDoseFrame, in size: WatchDoseSize, setting: WatchDoseSetting) -> [String] {
        let line = WatchWidgetContent.dose(frame, setting: setting, words: words)
        switch size {
        case .circular:
            let ring = WatchWidgetContent.doseRing(frame, setting: setting, words: words)
            // A ring that closes says "done" without a word.
            return [ring.symbol, ring.value, ring.spoken.full] + (ring.fraction >= 1 ? ["checkmark: closed ring"] : [])
        case .corner: return [line.symbol, line.corner, line.spoken.full]
        case .inline: return [line.symbol, line.inline, line.spoken.full]
        case .rectangular:
            let headline = switch line.headline {
            case let .time(text), let .message(text): text
            }
            return [line.symbol, headline, line.name, line.dose, line.detail, line.spoken.full].compactMap(\.self)
        }
    }

    private static func saysDone(
        _ frame: WatchDoseFrame, in size: WatchDoseSize, setting: WatchDoseSetting = .init()
    ) -> Bool {
        said(frame, in: size, setting: setting).contains { $0.contains("checkmark") || $0.contains(words.allDone) }
    }

    /// Everything the widget can be set to that says something of the day.
    private static let settings = [nil, "A", "B"].flatMap {
        [WatchDoseSetting(medication: $0), WatchDoseSetting(show: .taken, medication: $0)]
    }

    @Test("the cases cover every glance")
    func casesAreComplete() {
        let covered = Set(WatchDoseCase.all.map { item in
            switch item.frame.glance {
            case .dose: "dose"
            case .unknown: "unknown"
            case .stillOpen: "stillOpen"
            case .sending: "sending"
            case .allDone: "allDone"
            case .nothingPlanned: "nothingPlanned"
            }
        })
        #expect(covered == ["dose", "unknown", "stillOpen", "sending", "allDone", "nothingPlanned"])
        #expect(WatchDoseCase.all.allSatisfy { $0.isDone == ($0.frame.glance == .allDone) })
    }

    @Test("the lines say the case", arguments: WatchDoseCase.all)
    func lines(item: WatchDoseCase) {
        let line = WatchWidgetContent.dose(item.frame, words: Self.words)
        let headline = item.headline(Self.words)
        #expect(line.symbol == item.symbol)
        #expect(line.headline == (item.named == nil ? .message(headline) : .time(headline)))
        let bundle = item.frame.group.count > 1 ? Self.words.medications(item.frame.group.count) : nil
        #expect(line.name == bundle ?? item.named?.medicationName)
        #expect(line.detail == item.detail(Self.words))
        let first = item.frame.remembered == nil ? headline : item.detail(Self.words) ?? ""
        #expect(line.inline.hasPrefix(first), "inline and corner start with the same words, or with the age of an old state")
        #expect(line.corner == first, "the corner never names what is taken")
        let spoken = item.frame.group.map(\.medicationName) + [item.named?.medicationName, headline, item.detail(Self.words)]
            .compactMap(\.self)
        #expect(spoken.allSatisfy(line.spoken.full.contains))
        #expect(line.spoken.hidden == Self.words.nextDose, "hidden values are not spoken")
    }

    @Test("the ring says the case", arguments: WatchDoseCase.all)
    func ring(item: WatchDoseCase) {
        let ring = WatchWidgetContent.doseRing(item.frame, words: Self.words)
        #expect(ring.symbol == item.symbol)
        #expect(ring.value == item.ring(Self.words))
        #expect(ring.spoken == WatchWidgetContent.dose(item.frame, words: Self.words).spoken)
        #expect((ring.fraction >= 1) == (item.isDone && item.name != "all done, one skipped"))
        if item.count.isEmpty { #expect(ring.fraction == 0) }
        let count = WatchWidgetContent.doseRing(item.frame, setting: .init(show: .taken), words: Self.words)
        #expect(count.value == item.count)
        #expect(count.fraction == ring.fraction)
    }

    /// The phone's Lock Screen hid the name while the face on the wrist went
    /// on showing and speaking it.
    @Test("a hidden medication is named in no size, shown or spoken", arguments: WatchDoseSize.allCases)
    func hiddenName(size: WatchDoseSize) {
        var snapshot = WatchDoseCase.snapshot([WatchDoseCase.dose("Sertralin", 20)], at: 7)
        func said(_ setting: WatchDoseSetting = .init()) -> [String] {
            let frame = snapshot.doseFrame(at: WatchDoseCase.at(8), calendar: WatchDoseCase.calendar, tracker: .init())
            return Self.said(frame, in: size, setting: setting)
        }
        let settings = [
            WatchDoseSetting(),
            .init(medication: "Sertralin"),
            .init(show: .taken),
            .init(show: .taken, medication: "Sertralin")
        ]
        #expect(said().contains { $0.contains("Sertralin") }, "named while nothing is hidden")
        snapshot.extras = WatchSnapshotExtras(hidesMedicationNames: true)
        for setting in settings {
            #expect(!said(setting).contains { $0.contains("Sertralin") || $0.contains("5 mg") }, "\(setting)")
        }
        #expect(said().contains { $0.contains(Self.words.neutralDose) })
        #expect(snapshot.doses.first?.medicationName == "Sertralin", "the Watch app itself goes on naming it")
    }

    @Test("only a finished day reads as done, in every size", arguments: WatchDoseCase.all)
    func doneOnlyWhenDone(item: WatchDoseCase) {
        for size in WatchDoseSize.allCases {
            #expect(Self.saysDone(item.frame, in: size) == item.isDone, "\(size)")
        }
    }

    /// An old state looked like an open dose in the sizes without a second
    /// line: "08:00 Lisinopril", and "08:00" in the circle.
    @Test("a dose of which only an old state is known never looks open, in every size", arguments: [
        ("due, state from long before", "Lisinopril"), ("three due, state from long before", "3 Medikamente")
    ])
    func oldStateIsNamed(name: String, what: String) throws {
        let item = try #require(WatchDoseCase.all.first { $0.name == name })
        let open = WatchDoseCase.snapshot([WatchDoseCase.dose("Lisinopril", 8)], at: 7.9).doseFrame(
            at: WatchDoseCase.at(8.1), calendar: WatchDoseCase.calendar, tracker: .init()
        )
        #expect(open.dose != nil)
        let asOf = Self.words.asOf(Self.words.clock(WatchDoseCase.at(4)))
        for size in WatchDoseSize.allCases {
            let old = Self.said(item.frame, in: size, setting: .init()).dropLast()
            let time = Self.words.clock(WatchDoseCase.at(8))
            #expect(old.first != Self.said(open, in: size, setting: .init()).first, "another symbol: \(size)")
            if size == .circular {
                #expect(!old.contains(time), "no time beside a symbol that cannot say how old it is")
            } else {
                #expect(old.contains { $0.contains(asOf) }, "\(size)")
                #expect(old.contains { $0.contains(what) } == (size != .corner), "the corner never names what is taken: \(size)")
            }
        }
        #expect(WatchWidgetContent.dose(item.frame, words: Self.words).inline == "\(asOf), \(what)")
        // Known from the plan alone there is no time to name.
        var planned = item.frame
        planned.remembered = item.frame.remembered.map { .init(dose: $0.dose, asOf: nil) }
        #expect(WatchWidgetContent.dose(planned, words: Self.words).inline.hasPrefix(Self.words.openPhone))
    }

    /// Three doses in every combination, seen every half hour until the next
    /// noon, with and without a tap, from a fresh and from an old snapshot.
    /// The rule is written here a second time, on its own.
    @Test("no mix of doses, taps, and ages makes an open dose read as done", arguments: WatchDoseCase.State.allCases)
    func neverDoneWhileOpen(first: WatchDoseCase.State) {
        let states = WatchDoseCase.State.allCases
        var checked = 0
        for second in states {
            for third in states {
                let doses = [
                    WatchDoseCase.dose("A", 8, first), WatchDoseCase.dose("B", 13, second), WatchDoseCase.dose("C", 21, third)
                ]
                for sent in [0.5, 7.5, 12.9, 22] {
                    let snapshot = WatchDoseCase.snapshot(doses, at: sent)
                    for hour in stride(from: sent, through: 36, by: 0.5) {
                        for tap in Self.taps(on: doses[1], at: max(sent, hour - 0.1)) {
                            // Another setting from step to step, so each meets every mix.
                            let setting = Self.settings[checked % Self.settings.count]
                            let mine = snapshot.showing(medicationID: setting.medication, tracker: tap.tracker)
                            let frame = mine.snapshot.doseFrame(
                                at: WatchDoseCase.at(hour), calendar: WatchDoseCase.calendar, tracker: mine.tracker
                            )
                            let isSettled = doses.filter { setting.medication == nil || $0.medicationID == setting.medication }
                                .allSatisfy { !$0.isActionable || ($0.id == doses[1].id && tap.settles) }
                            let isKnown = hour < 24 && hour - sent <= 16
                            for size in WatchDoseSize.allCases where Self.saysDone(frame, in: size, setting: setting) {
                                #expect(
                                    isSettled && isKnown,
                                    "\(first) \(second) \(third), sent \(sent), at \(hour), \(tap.name), \(size), \(setting)"
                                )
                            }
                            checked += 1
                        }
                    }
                }
            }
        }
        #expect(checked > 1000)
    }

    private struct Tap {
        let name: String
        let tracker: WatchDoseTracker
        /// The iPhone has said that the dose is taken or skipped.
        let settles: Bool
    }

    private static func taps(on dose: WatchSnapshot.Dose, at hour: Double) -> [Tap] {
        [
            Tap(name: "no tap", tracker: WatchDoseTracker(), settles: false),
            Tap(name: "waiting", tracker: WatchDoseCase.tapped(dose, at: hour), settles: false),
            Tap(name: "unanswered", tracker: WatchDoseCase.tapped(dose, at: hour - 1), settles: false),
            Tap(name: "failed", tracker: WatchDoseCase.tapped(dose, at: hour, answer: .failed), settles: false),
            Tap(name: "snoozed", tracker: WatchDoseCase.tapped(dose, .snoozed, at: hour, answer: .saved), settles: false),
            Tap(name: "saved", tracker: WatchDoseCase.tapped(dose, at: hour, answer: .saved), settles: true),
            Tap(name: "skipped", tracker: WatchDoseCase.tapped(dose, .skipped, at: hour, answer: .queued), settles: true)
        ]
    }

    @Test("the gallery example names its dose at any hour", arguments: [0.5, 14, 23.5])
    func galleryExample(hour: Double) {
        let frame = WatchWidgetSample.doseFrame(now: WatchDoseCase.at(hour))
        #expect(frame.dose != nil && frame.counts?.scheduled == 3)
        #expect(WatchDoseSize.allCases.allSatisfy { !Self.saysDone(frame, in: $0) })
    }

    @Test("a score of an earlier day keeps its number, loses its band, and names its day")
    func earlierScore() {
        func score(_ hour: Double?) -> WidgetRingContent {
            WatchWidgetContent.score(
                .init(score: 82, band: "green", asOf: hour.map(WatchDoseCase.at)), now: WatchDoseCase.at(14), words: Self.words
            )
        }
        #expect(score(7).note == nil && score(7).tone == .band(.good))
        #expect(score(nil).note == nil, "an older iPhone does not say the day")
        let old = score(-10)
        #expect(old.value == "82" && old.note == "Di" && old.tone == .neutral && old.spoken.full.contains("Di"))
        #expect(old.hidden.note == nil)
    }
}
