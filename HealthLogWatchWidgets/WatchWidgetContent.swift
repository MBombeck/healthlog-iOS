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

    var nothingDue: String {
        String(localized: "Nothing due", bundle: bundle, locale: locale)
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

    var noMeasurements: String {
        String(localized: "No measurements yet", bundle: bundle, locale: locale)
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

enum WatchWidgetContent {
    /// "2 of 3 taken", or `nil` while the counts are unknown or nothing is planned.
    static func counts(_ frame: WatchDoseFrame, words: WatchWidgetWords = .init()) -> String? {
        guard let counts = frame.counts, counts.scheduled > 0 else { return nil }
        return words.taken(counts.taken, of: counts.scheduled)
    }

    /// The dose line. Every case of the glance has its own sentence and there
    /// is no default: a dose that is open, unknown, or still being sent never
    /// reads "All done".
    static func dose(_ frame: WatchDoseFrame, words: WatchWidgetWords = .init()) -> WidgetDoseContent {
        let detail = doseDetail(frame, words: words)
        func message(_ symbol: String, _ text: String) -> WidgetDoseContent {
            .message(title: words.nextDose, symbol: symbol, text: text, detail: detail)
        }
        return switch frame.glance {
        case let .dose(dose):
            .open(
                title: words.nextDose, symbol: dose.isInjection ? "syringe" : "pills.fill",
                time: doseTime(dose, at: frame.date, words: words), name: dose.medicationName, dose: dose.doseText, detail: detail
            )
        case .unknown: message("exclamationmark.arrow.circlepath", words.openPhone)
        case .stillOpen: message("pills", words.stillOpen)
        // Tapped here, not confirmed yet: no check mark before the answer.
        case .sending: message("arrow.triangle.2.circlepath", words.sending)
        case .allDone: message("checkmark.circle", words.allDone)
        // Sign and sentence of the iPhone's next-dose widget.
        case .nothingDue: message("checkmark.circle", words.nothingDue)
        }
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
    /// is done. A day without a planned dose stays empty and has no "0/0", and
    /// so does the ring while a dose of the evening before is named.
    static func doseRing(_ frame: WatchDoseFrame, words: WatchWidgetWords = .init()) -> WidgetRingContent {
        let line = dose(frame, words: words)
        let planned = namesEarlierDay(frame, words: words) ? nil : frame.counts.flatMap { $0.scheduled > 0 ? $0 : nil }
        let fraction = planned.map { max(0, min(1, Double($0.taken) / Double($0.scheduled))) } ?? 0
        return WidgetRingContent(
            symbol: line.symbol,
            bandSymbol: nil,
            value: planned.map { "\($0.taken)/\($0.scheduled)" } ?? WidgetRingContent.missing,
            fraction: frame.glance == .allDone ? fraction : min(fraction, openRingLimit),
            tone: nil,
            spoken: line.spoken
        )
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
            WidgetReadingContent(
                kindRaw: $0.kindRaw, title: $0.title, symbol: $0.symbol, value: $0.formattedValue, unit: $0.unit,
                taken: WidgetReadingAge.text(
                    for: $0.recordedAt, now: now, calendar: words.calendar, locale: words.locale, clock: words.clock
                )
            )
        }
    }
}

// MARK: - The dose in every size

/// The dose complication in one of its sizes. The widget and the tests draw
/// this one view, so what is tested is what the face shows.
struct WatchDoseBlock: View {
    enum Size: CaseIterable {
        case circular, corner, inline, rectangular
    }

    let frame: WatchDoseFrame
    let size: Size
    var words = WatchWidgetWords()

    var body: some View {
        switch size {
        case .circular: WidgetSmallRing(content: WatchWidgetContent.doseRing(frame, words: words), surface: .watchNextDose)
        case .corner: line(.corner)
        case .inline: line(.inline)
        case .rectangular: line(.rectangular)
        }
    }

    private func line(_ form: WidgetDoseBlock.Form) -> some View {
        WidgetDoseBlock(content: WatchWidgetContent.dose(frame, words: words), form: form, surface: .watchNextDose)
    }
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
