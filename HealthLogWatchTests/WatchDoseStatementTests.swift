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
    /// The number in the ring.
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
    static func snapshot(_ doses: [WatchSnapshot.Dose], at hour: Double, dosesAsOf: Double? = nil) -> WatchSnapshot {
        let today = doses.filter { $0.isFromDayBefore != true }
        return WatchSnapshot(
            doses: doses, scheduledCount: today.count, takenCount: today.count(where: \.isTaken), recentMoodScore: nil,
            signedIn: true, generatedAt: at(hour), dosesAsOf: at(dosesAsOf ?? hour), ownerHash: "a"
        )
    }

    static func tapped(
        _ dose: WatchSnapshot.Dose, _ status: WatchIntakeStatus = .taken, at hour: Double, answer: WatchAckOutcome? = nil
    ) -> WatchDoseTracker {
        var tracker = WatchDoseTracker()
        tracker.record(
            doseID: dose.id, actionID: "a1", status: status, at: at(hour), snoozeMinutes: 30, medicationID: dose.medicationID,
            slot: dose.scheduledAt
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

    static let all: [WatchDoseCase] = open + unknown + waiting + done

    private static let open: [WatchDoseCase] = {
        let morning = dose("Lisinopril", 8)
        let evening = dose("Lisinopril", 20)
        let long = dose("Levothyroxin-Natrium", 20, text: "100 µg")
        let late = dose("Lisinopril", -0.5, dayBefore: true)
        let time: @Sendable (Double) -> @Sendable (WatchWidgetWords) -> String = { hour in { $0.clock(at(hour)) } }
        return [
            .init(
                name: "dose", frame: frame(snapshot([dose("Lisinopril", 8, .taken), dose("Zink", 9, .taken), evening], at: 14), 14),
                symbol: "pills.fill", headline: time(20), detail: { $0.taken(2, of: 3) }, count: "2/3"
            ),
            .init(
                name: "long name", frame: frame(snapshot([dose("Zink", 8, .taken), long], at: 14), 14),
                symbol: "pills.fill", headline: time(20), detail: { $0.taken(1, of: 2) }, count: "1/2"
            ),
            // The day's count is 2 of 2 and leaves out the dose of last night,
            // so it is not said beside it.
            .init(
                name: "last night's dose",
                frame: frame(snapshot([late, dose("Zink", 0.1, .taken), dose("Zink", 0.2, .taken)], at: 0.5), 0.5),
                symbol: "pills.fill", headline: { "\(tuesday($0.locale)) \($0.clock(at(-0.5)))" }, detail: { _ in nil },
                count: "—"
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
                symbol: phoneSymbol, headline: { $0.openPhone }, detail: { _ in nil }, count: "—"
            ),
            .init(
                name: "nothing received", frame: frame(.placeholder, 14),
                symbol: phoneSymbol, headline: { $0.openPhone }, detail: { _ in nil }, count: "—"
            ),
            .init(
                name: "due, state from long before", frame: frame(snapshot([morning, dose("Zink", 7, .taken)], at: 8, dosesAsOf: 4), 8.1),
                symbol: phoneSymbol, headline: { $0.openPhone }, detail: { $0.taken(1, of: 2) }, count: "1/2"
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
            symbol: "checkmark.circle", headline: { $0.allDone }, detail: { $0.taken(2, of: 2) }, count: "2/2", isDone: true
        ),
        .init(
            name: "all done, one skipped", frame: frame(snapshot([dose("Lisinopril", 8, .taken), dose("Zink", 9, .skipped)], at: 14), 14),
            symbol: "checkmark.circle", headline: { $0.allDone }, detail: { $0.taken(1, of: 2) }, count: "1/2", isDone: true
        ),
        .init(
            name: "nothing planned", frame: frame(snapshot([], at: 14), 14),
            symbol: "checkmark.circle", headline: { $0.nothingDue }, detail: { _ in nil }, count: "—", isDone: true
        )
    ]
}

/// What the dose complication says, case by case and in every size (#366).
/// The one rule above all: a dose that is open, unknown, or on its way never
/// reads as done.
@Suite("Watch dose widget: the statement in every size (#366)")
@MainActor
struct WatchDoseStatementTests {
    private static let words = WatchWidgetWords(
        bundle: .main, locale: Locale(identifier: "de_DE"), calendar: WatchDoseCase.calendar
    )

    /// Every text and symbol one size shows or speaks.
    private static func said(_ frame: WatchDoseFrame, in size: WatchDoseBlock.Size) -> [String] {
        let line = WatchWidgetContent.dose(frame, words: words)
        switch size {
        case .circular:
            let ring = WatchWidgetContent.doseRing(frame, words: words)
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

    private static func saysDone(_ frame: WatchDoseFrame, in size: WatchDoseBlock.Size) -> Bool {
        said(frame, in: size).contains { $0.contains("checkmark") || $0.contains(words.allDone) }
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
            case .nothingDue: "nothingDue"
            }
        })
        #expect(covered == ["dose", "unknown", "stillOpen", "sending", "allDone", "nothingDue"])
        #expect(WatchDoseCase.all.allSatisfy { $0.isDone == [.allDone, .nothingDue].contains($0.frame.glance) })
        #expect(Self.words.nothingDue != Self.words.allDone)
    }

    @Test("the lines say the case", arguments: WatchDoseCase.all)
    func lines(item: WatchDoseCase) {
        let line = WatchWidgetContent.dose(item.frame, words: Self.words)
        let headline = item.headline(Self.words)
        #expect(line.symbol == item.symbol)
        #expect(line.headline == (item.frame.dose == nil ? .message(headline) : .time(headline)))
        #expect(line.name == item.frame.dose?.medicationName)
        #expect(line.detail == item.detail(Self.words))
        #expect(line.inline.hasPrefix(headline), "inline and corner start with the same words")
        #expect(line.corner == headline, "the corner never names what is taken")
        let spoken = [item.frame.dose?.medicationName, headline, item.detail(Self.words)].compactMap(\.self)
        #expect(spoken.allSatisfy(line.spoken.full.contains))
        #expect(line.spoken.hidden == Self.words.nextDose, "hidden values are not spoken")
    }

    @Test("the ring says the case", arguments: WatchDoseCase.all)
    func ring(item: WatchDoseCase) {
        let ring = WatchWidgetContent.doseRing(item.frame, words: Self.words)
        #expect(ring.symbol == item.symbol)
        #expect(ring.value == item.count)
        #expect(ring.spoken == WatchWidgetContent.dose(item.frame, words: Self.words).spoken)
        #expect((ring.fraction >= 1) == (item.isDone && item.name == "all done"))
        if item.count == WidgetRingContent.missing { #expect(ring.fraction == 0) }
    }

    @Test("only a finished day reads as done, in every size", arguments: WatchDoseCase.all)
    func doneOnlyWhenDone(item: WatchDoseCase) {
        for size in WatchDoseBlock.Size.allCases {
            #expect(Self.saysDone(item.frame, in: size) == item.isDone, "\(size)")
        }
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
                            let frame = snapshot.doseFrame(
                                at: WatchDoseCase.at(hour),
                                calendar: WatchDoseCase.calendar,
                                tracker: tap.tracker
                            )
                            let isSettled = doses.allSatisfy { !$0.isActionable || ($0.id == doses[1].id && tap.settles) }
                            let isKnown = hour < 24 && hour - sent <= 16
                            for size in WatchDoseBlock.Size.allCases where Self.saysDone(frame, in: size) {
                                #expect(isSettled && isKnown, "\(first) \(second) \(third), sent \(sent), at \(hour), \(tap.name), \(size)")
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
        #expect(WatchDoseBlock.Size.allCases.allSatisfy { !Self.saysDone(frame, in: $0) })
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
