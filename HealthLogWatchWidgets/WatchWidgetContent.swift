import SwiftUI
import WidgetKit

// Fills the shared widget blocks from the Watch snapshot. Pure, so the Watch
// tests build the same content the face shows.

/// The words of the Watch widgets. The tests hand in one language's bundle.
struct WatchWidgetWords {
    var bundle: Bundle = .main
    var locale: Locale = .current
    var calendar: Calendar = .current

    var nextDose: String {
        String(localized: "Next dose", bundle: bundle, locale: locale)
    }

    var healthScore: String {
        String(localized: "Health score", bundle: bundle, locale: locale)
    }

    var allDone: String {
        String(localized: "All done", bundle: bundle, locale: locale)
    }

    var stillOpen: String {
        String(localized: "Still open", bundle: bundle, locale: locale)
    }

    var sending: String {
        String(localized: "Sending…", bundle: bundle, locale: locale)
    }

    var openPhone: String {
        String(localized: "Open iPhone app", bundle: bundle, locale: locale)
    }

    var nothingDue: String {
        String(localized: "widget.next_dose.empty", bundle: bundle, locale: locale)
    }

    var taken: String {
        String(localized: "widget.next_dose.taken", bundle: bundle, locale: locale)
    }

    var takenToday: String {
        String(localized: "widget.dose.show.taken", bundle: bundle, locale: locale)
    }

    var tapAgain: String {
        String(localized: "widget.dose.tap_again", bundle: bundle, locale: locale)
    }

    var medicationGone: String {
        String(localized: "widget.dose.medication.gone", bundle: bundle, locale: locale)
    }

    var medicationsOff: String {
        String(localized: "widget.module_off.medications", bundle: bundle, locale: locale)
    }

    func medications(_ count: Int) -> String {
        String(localized: "widget.dose.count \(count)", bundle: bundle, locale: locale)
    }

    func asOf(_ time: String) -> String {
        String(localized: "As of \(time)", bundle: bundle, locale: locale)
    }

    /// The clock for the few points inside the ring.
    func ringClock(_ date: Date) -> WidgetRingClock {
        WidgetRingClock(clock(date))
    }

    /// "Tomorrow 08:00".
    func tomorrow(_ date: Date) -> String {
        WidgetReadingAge.ahead(date, now: .distantPast, calendar: calendar, locale: locale, clock: clock)
    }

    var noMeasurements: String {
        String(localized: "No measurements yet", bundle: bundle, locale: locale)
    }

    /// In the place of the medication while the person hides its name.
    var neutralDose: String {
        String(localized: "Medication reminder", bundle: bundle, locale: locale)
    }

    /// The two names of the gallery example.
    var bloodPressure: String {
        String(localized: "Blood pressure", bundle: bundle, locale: locale)
    }

    var vitaminD: String {
        String(localized: "Vitamin D", bundle: bundle, locale: locale)
    }

    func taken(_ taken: Int, of scheduled: Int) -> String {
        String(localized: "\(taken) of \(scheduled) taken", bundle: bundle, locale: locale)
    }

    func clock(_ date: Date) -> String {
        HLTimeFormat.shortTime(date, locale: locale, timeZone: calendar.timeZone)
    }
}

/// What the dose widget is set to (#368), as the drawing needs it.
struct WatchDoseSetting: Equatable {
    enum Show {
        case next, taken
    }

    var show = Show.next
    /// The name of the one medication it is set to.
    var medication: String?
    /// Neither a dose nor a count to show, whatever the iPhone sent.
    var replacement: Replacement?
    /// The first tap on "Take" landed; the next one confirms.
    var isArmed = false

    enum Replacement {
        case medicationGone, moduleOff
    }
}

enum WatchWidgetContent {
    /// "2 of 3 taken", or `nil` while the counts are unknown or nothing is planned.
    static func counts(_ frame: WatchDoseFrame, words: WatchWidgetWords = .init()) -> String? {
        guard let counts = frame.counts, counts.scheduled > 0 else { return nil }
        return words.taken(counts.taken, of: counts.scheduled)
    }

    /// The dose line. Every case of the glance has its own sentence and there
    /// is no default: a dose that is open, unknown, or still being sent never
    /// reads "All done".
    static func dose(
        _ frame: WatchDoseFrame, setting: WatchDoseSetting = .init(), words: WatchWidgetWords = .init()
    ) -> WidgetDoseContent {
        let title = setting.show == .taken ? words.takenToday : words.nextDose
        var setting = setting
        if frame.hidesName, setting.medication != nil { setting.medication = words.neutralDose }
        switch setting.replacement {
        case .medicationGone: return .message(title: title, symbol: "pills", text: words.medicationGone)
        case .moduleOff: return .message(title: title, symbol: "moon.zzz", text: words.medicationsOff)
        case nil: break
        }
        if setting.show == .taken { return takenToday(frame, setting: setting, title: title, words: words) }
        let detail = setting.isArmed ? words.tapAgain : doseDetail(frame, words: words)
        func message(_ symbol: String, _ text: String, _ detail: String?) -> WidgetDoseContent {
            .message(title: title, symbol: symbol, text: text, detail: detail)
        }
        func named(
            _ dose: WatchSnapshot.Dose, _ frame: WatchDoseFrame, symbol: String, detail: String?, oldState: String? = nil
        ) -> WidgetDoseContent {
            let isBundle = frame.group.count > 1
            let hidesName = frame.hidesName
            return .open(
                title: title, symbol: symbol, time: doseTime(dose, at: frame.date, words: words),
                name: isBundle ? words.medications(frame.group.count) : name(of: dose, frame, words: words),
                spokenName: isBundle && !hidesName ? frame.group.map(\.medicationName).joined(separator: ", ") : nil,
                dose: isBundle || hidesName ? "" : dose.doseText, detail: detail, oldState: oldState
            )
        }
        switch frame.glance {
        case let .dose(dose):
            return named(dose, frame, symbol: dose.isInjection && frame.group.count < 2 ? "syringe" : "pills.fill", detail: detail)
        case .unknown:
            guard let remembered = frame.remembered else { return message(phoneSymbol, words.openPhone, detail) }
            // Named with the time its state is from, in every size: it may
            // have been taken since.
            let state = remembered.asOf.map {
                words.asOf(WatchValueDate.text($0, at: frame.date, calendar: words.calendar, locale: words.locale))
            } ?? words.openPhone
            return named(remembered.dose, frame, symbol: phoneSymbol, detail: state, oldState: state)
        case .stillOpen: return message("pills", words.stillOpen, detail)
        // Tapped here, not confirmed yet: no check mark before the answer.
        case .sending: return message("arrow.triangle.2.circlepath", words.sending, detail)
        case .allDone: return allDone(frame, setting: setting, title: title, words: words)
        case .nothingPlanned: return message(nothingSymbol, words.nothingDue, afterwards(frame, setting: setting, words: words))
        }
    }

    private static let phoneSymbol = "exclamationmark.arrow.circlepath"
    private static let nothingSymbol = "calendar"

    /// Every dose is settled. For one medication that is no word about the
    /// others, so its name stands under it, and a skipped dose is not "taken".
    private static func allDone(
        _ frame: WatchDoseFrame, setting: WatchDoseSetting, title: String, words: WatchWidgetWords
    ) -> WidgetDoseContent {
        let detail = afterwards(frame, setting: setting, words: words)
        guard setting.medication != nil else {
            return .message(title: title, symbol: "checkmark.circle", text: words.allDone, detail: detail)
        }
        let isTaken = frame.counts.map { $0.taken == $0.scheduled } == true
        return .message(
            title: title, symbol: isTaken ? "checkmark.circle" : nothingSymbol, text: isTaken ? words.taken : words.nothingDue,
            detail: detail
        )
    }

    /// The name of the one medication, or when the next day begins.
    private static func afterwards(_ frame: WatchDoseFrame, setting: WatchDoseSetting, words: WatchWidgetWords) -> String? {
        setting.medication ?? frame.later.map { words.tomorrow($0.scheduledAt) }
    }

    /// "2 of 3 taken" as the line itself, and under it what is still to come.
    /// Without the count of this day it says what the next dose would say.
    private static func takenToday(
        _ frame: WatchDoseFrame, setting: WatchDoseSetting, title: String, words: WatchWidgetWords
    ) -> WidgetDoseContent {
        guard frame.counts != nil else {
            return .message(title: title, symbol: phoneSymbol, text: words.openPhone, detail: setting.medication)
        }
        guard let taken = counts(frame, words: words) else {
            return .message(title: title, symbol: nothingSymbol, text: words.nothingDue, detail: setting.medication)
        }
        let next = frame.dose.map { "\(doseTime($0, at: frame.date, words: words)) \(name(of: $0, frame, words: words))" }
        let isDone = frame.glance == .allDone && frame.counts.map { $0.taken == $0.scheduled } == true
        let detail = frame.isUnsure || frame.glance == .unknown ? words.openPhone
            : frame.isSending ? words.sending : next ?? setting.medication
        return .message(title: title, symbol: isDone ? "checkmark.circle" : "pills", text: taken, detail: detail)
    }

    /// The one place a dose gets its name on the face: a neutral label while
    /// the person hides it (``WatchDoseFrame/hidesName``).
    private static func name(of dose: WatchSnapshot.Dose, _ frame: WatchDoseFrame, words: WatchWidgetWords) -> String {
        frame.hidesName ? words.neutralDose : dose.medicationName
    }

    /// "20:00". A dose of the evening before that is still open names its day,
    /// "Tue 23:30", or after midnight it would read as tonight's.
    private static func doseTime(_ dose: WatchSnapshot.Dose, at now: Date, words: WatchWidgetWords) -> String {
        let day = WatchValueDate.shortDay(dose.scheduledAt, at: now, calendar: words.calendar, locale: words.locale)
        return [day, words.clock(dose.scheduledAt)].compactMap(\.self).joined(separator: " ")
    }

    /// Under the dose: a tap the iPhone has not answered, before the count
    /// that does not have it yet.
    private static func doseDetail(_ frame: WatchDoseFrame, words: WatchWidgetWords) -> String? {
        if frame.isUnsure, frame.glance != .unknown { return words.openPhone }
        if frame.isSending, frame.glance != .sending { return words.sending }
        return namesEarlierDay(frame, words: words) ? nil : counts(frame, words: words)
    }

    /// An open dose of the evening before is named. The count is of today and
    /// leaves that dose out: "2 of 2 taken" under it reads as a contradiction.
    private static func namesEarlierDay(_ frame: WatchDoseFrame, words: WatchWidgetWords) -> Bool {
        guard let dose = frame.dose else { return false }
        return WatchValueDate.shortDay(dose.scheduledAt, at: frame.date, calendar: words.calendar, locale: words.locale) != nil
    }

    /// How far the dose ring fills while something is open or unknown.
    static let openRingLimit = 0.85

    /// Today's doses as a ring, with the symbol and the sentence of the dose
    /// line. A closed ring reads as a finished day, so it closes only when all
    /// is done: the count leaves out an open dose of the evening before. A day
    /// without a planned dose stays empty and has no "0/0".
    /// Set to the next dose the ring holds its time (#368), set to "taken
    /// today" the count.
    static func doseRing(
        _ frame: WatchDoseFrame, setting: WatchDoseSetting = .init(), words: WatchWidgetWords = .init()
    ) -> WidgetRingContent {
        let line = dose(frame, setting: setting, words: words)
        guard setting.replacement == nil else {
            return .nextDose(symbol: line.symbol, time: nil, fraction: 0, spoken: line.spoken)
        }
        let planned = frame.counts.flatMap { $0.scheduled > 0 ? $0 : nil }
        let share = planned.map { max(0, min(1, Double($0.taken) / Double($0.scheduled))) } ?? 0
        let fraction = frame.glance == .allDone ? share : min(share, openRingLimit)
        // An earlier dose is open, without a time to name: the count says so.
        guard setting.show == .taken || frame.glance == .stillOpen else {
            // The ring has no room to say how old a state is, and a time alone
            // reads as open. The symbol then stands without one.
            let time = frame.dose.map { words.ringClock($0.scheduledAt) }
            return .nextDose(symbol: line.symbol, time: time, fraction: fraction, spoken: line.spoken)
        }
        return WidgetRingContent(
            symbol: line.symbol,
            bandSymbol: nil,
            value: planned.map { "\($0.taken)/\($0.scheduled)" } ?? "",
            fraction: fraction,
            tone: nil,
            spoken: line.spoken
        )
    }

    /// The band of a ring, for VoiceOver only.
    static func spokenBand(_ tone: HLScoreRingTone) -> String? {
        tone.spokenWord()
    }

    /// The score ring. The band is spoken and never painted as a word. A score
    /// of an earlier day stays, without its band and with its day (F13).
    static func score(
        _ glance: WatchSnapshot.HealthScoreGlance?, now: Date, words: WatchWidgetWords = .init()
    ) -> WidgetRingContent {
        let day = glance?.asOf.flatMap {
            WatchValueDate.shortDay($0, at: now, calendar: words.calendar, locale: words.locale)
        }
        let word = HLScoreRingTone
            .resolve(serverBand: glance?.signalBand, hasValue: glance != nil, isFromToday: day == nil).spokenWord()
        let spoken = [glance.map { "\($0.score)" }, word, day].compactMap(\.self).joined(separator: ", ")
        return .score(
            glance?.score, band: day == nil ? glance?.signalBand : nil, title: words.healthScore, spoken: spoken, note: day
        )
    }

    static func reading(
        _ measurement: WatchSnapshot.LatestMeasurement?, now: Date, words: WatchWidgetWords = .init()
    ) -> WidgetReadingContent? {
        measurement.map {
            var content = WidgetReadingContent(
                kindRaw: $0.kindRaw, title: $0.title, symbol: $0.symbol, value: $0.formattedValue, unit: $0.unit,
                taken: WidgetReadingAge.text(
                    for: $0.recordedAt, now: now, calendar: words.calendar, locale: words.locale, clock: words.clock
                )
            )
            let (calendar, locale) = (words.calendar, words.locale)
            content.day = WidgetReadingAge.earlierDay(for: $0.recordedAt, now: now, calendar: calendar, locale: locale)
            content.shortDay = WidgetReadingAge.shortDay(for: $0.recordedAt, now: now, calendar: calendar, locale: locale)
            content.circleDay = WidgetReadingAge.circleDay(for: $0.recordedAt, now: now, calendar: calendar, locale: locale)
            return content
        }
    }
}

// MARK: - The dose in every size

/// The dose complication in one of its sizes. The widget and the tests draw
/// this one view, so what is tested is what the face shows.
struct WatchDoseBlock<Action: View>: View {
    let frame: WatchDoseFrame
    let size: WatchDoseSize
    var setting = WatchDoseSetting()
    var words = WatchWidgetWords()
    /// The "Take" button of the rectangle.
    @ViewBuilder var action: Action

    var body: some View {
        switch size {
        case .circular:
            WidgetSmallRing(content: WatchWidgetContent.doseRing(frame, setting: setting, words: words), surface: .watchNextDose)
        case .corner: line(.corner)
        case .inline: line(.inline)
        case .rectangular: line(.rectangular)
        }
    }

    private func line(_ form: WidgetDoseForm) -> some View {
        WidgetDoseBlock(
            content: WatchWidgetContent.dose(frame, setting: setting, words: words), form: form, surface: .watchNextDose
        ) { action }
    }
}

extension WatchDoseBlock where Action == EmptyView {
    init(
        frame: WatchDoseFrame, size: WatchDoseSize, setting: WatchDoseSetting = .init(), words: WatchWidgetWords = .init()
    ) {
        self.init(frame: frame, size: size, setting: setting, words: words) { EmptyView() }
    }
}

enum WatchDoseSize: CaseIterable {
    case circular, corner, inline, rectangular
}

// MARK: - Gallery

/// Example values for the widget gallery before the iPhone has sent anything.
/// They stand in the gallery only: a placed widget never shows them.
enum WatchWidgetSample {
    static func shown<Entry>(_ entry: Entry, isPreview: Bool, sample: (Entry) -> Entry?) -> Entry {
        isPreview ? sample(entry) ?? entry : entry
    }

    static func dose(now: Date, calendar: Calendar = .current) -> WatchSnapshot.Dose {
        WatchSnapshot.Dose(
            id: "sample", medicationName: WatchWidgetWords().vitaminD, doseText: "",
            scheduledAt: calendar.date(bySettingHour: 20, minute: 0, second: 0, of: now) ?? now,
            isTaken: false, isActionable: true, isInjection: false
        )
    }

    /// The example dose is named at any hour, also after 20:00.
    static func doseFrame(now: Date) -> WatchDoseFrame {
        WatchDoseFrame(
            date: now, glance: .dose(dose(now: now)), counts: .init(taken: 2, scheduled: 3), isSending: false, isUnsure: false
        )
    }

    static func snapshot(now: Date, calendar: Calendar = .current) -> WatchSnapshot {
        WatchSnapshot(
            doses: [dose(now: now, calendar: calendar)], scheduledCount: 3, takenCount: 2, recentMoodScore: nil,
            signedIn: true, healthScore: .init(score: 82, band: "green"),
            latestMeasurement: .init(
                kindRaw: "bloodPressure", title: WatchWidgetWords().bloodPressure, formattedValue: "128/82",
                unit: "mmHg", symbol: WatchMeasurementKind.bloodPressure.symbol, recordedAt: now
            ),
            generatedAt: now
        )
    }
}

/// Passes everything through to `base`. Only a gallery request that `base`
/// answers with an empty entry gets the example instead.
struct WatchGalleryProvider<Base: TimelineProvider>: TimelineProvider where Base.Entry: Sendable {
    let base: Base
    /// The example for an empty entry, `nil` for one that already shows data.
    let sample: @Sendable (Base.Entry) -> Base.Entry?

    func placeholder(in context: Context) -> Base.Entry {
        base.placeholder(in: context)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (Base.Entry) -> Void) {
        let isPreview = context.isPreview
        base.getSnapshot(in: context) { [sample] entry in
            completion(WatchWidgetSample.shown(entry, isPreview: isPreview, sample: sample))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<Base.Entry>) -> Void) {
        base.getTimeline(in: context, completion: completion)
    }
}
