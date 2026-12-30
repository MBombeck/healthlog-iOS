import SwiftUI
import WidgetKit

// "My overview" on the Watch (#370): up to three round slots, each of the
// person's choice and each with its own target. A slot shows what its own
// widget shows, by the same rules and in the same blocks.

extension WatchWidgetWords {
    var overview: String {
        String(localized: "My overview", bundle: bundle, locale: locale)
    }

    var newEntry: String {
        String(localized: "watch.overview.log", bundle: bundle, locale: locale)
    }

    var emptySlot: String {
        String(localized: "watch.overview.empty", bundle: bundle, locale: locale)
    }

    var reading: String {
        String(localized: "watch.overview.reading", bundle: bundle, locale: locale)
    }

    func logName(_ kind: WatchMeasurementKind) -> String {
        switch kind {
        case .bloodPressure: String(localized: "Log blood pressure", bundle: bundle, locale: locale)
        case .weight: String(localized: "Log weight", bundle: bundle, locale: locale)
        case .glucose: String(localized: "Log glucose", bundle: bundle, locale: locale)
        case .pulse: String(localized: "Log pulse", bundle: bundle, locale: locale)
        }
    }
}

/// One slot, ready to paint.
struct WatchOverviewSlot: Identifiable, Equatable, Sendable {
    enum Face: Equatable, Sendable {
        case ring(WidgetRingContent)
        /// `nil` before the first reading.
        case reading(WidgetReadingContent?)
        /// Today's mood.
        case mood(Int)
        /// Opens an entry: the symbol of what is entered, with a plus.
        case log(String)
    }

    let id: String
    let face: Face
    /// `nil` in a picture: an image cannot draw a link.
    var link: URL?
    let spoken: WidgetSpokenLabel
}

/// What stands in the slots, by the ids a placed widget stores. They are the
/// phone widget's (``WidgetOverviewPlan``) and never change.
enum WatchOverviewPlan {
    static let maximum = 3
    /// Leaves its slot free.
    static let empty = "none"
    private static let logPrefix = "log:"

    static func log(_ kind: WatchMeasurementKind) -> String {
        logPrefix + kind.rawValue
    }

    static func logKind(_ id: String) -> WatchMeasurementKind? {
        id.hasPrefix(logPrefix) ? WatchMeasurementKind(rawValue: String(id.dropFirst(logPrefix.count))) : nil
    }

    /// The slots of one widget. A slot nobody set shows what stands there by
    /// default, or the next default when that one was picked elsewhere. A
    /// slot whose area is switched off is left out.
    static func slots(chosen: [String?], snapshot: WatchSnapshot) -> [String] {
        let picked = Set(chosen.compactMap(\.self))
        let defaults = WidgetOverviewPlan.defaults(
            maximum: .max,
            homeRings: WatchRingBoard.homeRings(snapshot),
            hasSteps: false,
            isMoodOn: snapshot.isModuleOn("mood"),
            isMedicationOn: snapshot.isModuleOn("medications")
        )
        var unused = defaults.filter { !picked.contains($0) }
        var seen = Set<String>()
        return (0 ..< maximum).compactMap { index in
            let id: String
            if index < chosen.count, let choice = chosen[index] {
                id = choice
            } else {
                guard !unused.isEmpty else { return nil }
                let own = index < defaults.count ? unused.firstIndex(of: defaults[index]) : nil
                id = unused.remove(at: own ?? 0)
            }
            return id != empty && isOn(id, in: snapshot) && seen.insert(id).inserted ? id : nil
        }
    }

    static func isOn(_ id: String, in snapshot: WatchSnapshot) -> Bool {
        switch id {
        case WidgetOverviewPlan.dose: snapshot.isModuleOn("medications")
        case WidgetOverviewPlan.mood: snapshot.isModuleOn("mood")
        default: WidgetRingKind(rawValue: id).map { WatchRingBoard.isOn($0, in: snapshot) } ?? true
        }
    }

    /// The picker's list, what stands there by default first.
    static func offered(_ snapshot: WatchSnapshot) -> [String] {
        let rings = WatchRingBoard.offered(snapshot).map(\.rawValue)
        let logs = [WatchMeasurementKind.bloodPressure, .weight, .glucose, .pulse].map(log)
        let readings = (snapshot.extras?.readings ?? []).map { WidgetOverviewPlan.reading($0.id) }
        return ([WidgetOverviewPlan.dose, WidgetOverviewPlan.latest] + rings + [WidgetOverviewPlan.mood])
            .filter { isOn($0, in: snapshot) } + readings + logs + [empty]
    }

    /// Name and symbol of any id this build knows, its data at hand or not.
    static func title(_ id: String, snapshot: WatchSnapshot?, words: WatchWidgetWords = .init()) -> (name: String, symbol: String)? {
        switch id {
        case WidgetOverviewPlan.dose: return (words.nextDose, "pills.fill")
        case WidgetOverviewPlan.latest: return (words.latestValue, "clock.arrow.circlepath")
        case WidgetOverviewPlan.mood: return (words.mood, WidgetValueChoice.moodNeutral)
        case WidgetOverviewPlan.log: return (words.newEntry, "plus")
        case empty: return (words.emptySlot, "circle.dashed")
        default: break
        }
        if let ring = WidgetRingKind(rawValue: id) { return (words.ringName(ring), ring.symbol) }
        if let kind = logKind(id) { return (words.logName(kind), kind.symbol) }
        guard let kindRaw = WidgetOverviewPlan.readingKind(id) else { return nil }
        if let latest = snapshot?.extras?.readings?.first(where: { $0.id == kindRaw })?.latest { return (latest.title, latest.symbol) }
        // Its data is away: the name stays, so the setting does too.
        guard let kind = WatchMeasurementKind(rawValue: kindRaw) else { return (words.reading, "waveform.path.ecg") }
        return (words.kindName(kind), kind.symbol)
    }
}

/// The widget at one moment: the line over the slots, and the slots.
struct WatchOverviewContent: Equatable, Sendable {
    /// The dose in words, because its ring only counts: "20:00 Lisinopril",
    /// "Still open". Without a slot about the doses the widget's name.
    let title: String
    /// A line about the doses is private, the widget's name is not.
    let isTitlePrivate: Bool
    var slots: [WatchOverviewSlot]

    /// The slots that count doses and need the line to say how they stand.
    static let doseSlots: Set<String> = [WidgetOverviewPlan.dose, WidgetRingKind.medications.rawValue]

    static func make(
        ids: [String], snapshot: WatchSnapshot, frame: WatchDoseFrame, words: WatchWidgetWords = .init()
    ) -> WatchOverviewContent {
        let slots = ids.compactMap { slot($0, snapshot: snapshot, frame: frame, words: words) }
        guard !doseSlots.isDisjoint(with: ids) else {
            return WatchOverviewContent(title: words.overview, isTitlePrivate: false, slots: slots)
        }
        let dose = WatchWidgetContent.dose(frame, words: words)
        return WatchOverviewContent(title: dose.inline, isTitlePrivate: dose.name != nil, slots: slots)
    }

    private static func slot(
        _ id: String, snapshot: WatchSnapshot, frame: WatchDoseFrame, words: WatchWidgetWords
    ) -> WatchOverviewSlot? {
        let now = frame.date
        if id == WidgetOverviewPlan.dose {
            let ring = WatchRingBoard.doseRing(frame, words: words)
            return WatchOverviewSlot(id: id, face: .ring(ring), link: WatchRoute.medications.url, spoken: ring.spoken)
        }
        if let kind = WidgetRingKind(rawValue: id) {
            let ring = WatchRingBoard.content(kind, snapshot: snapshot, frame: frame, words: words)
            return WatchOverviewSlot(id: id, face: .ring(ring), link: kind.link, spoken: ring.spoken)
        }
        guard let title = WatchOverviewPlan.title(id, snapshot: snapshot, words: words) else { return nil }
        if id == WidgetOverviewPlan.log || WatchOverviewPlan.logKind(id) != nil {
            return WatchOverviewSlot(
                id: id, face: .log(title.symbol), link: WatchRoute.measure(WatchOverviewPlan.logKind(id)).url,
                spoken: .make(name: title.name, parts: [])
            )
        }
        if id == WidgetOverviewPlan.mood {
            return moodSlot(snapshot, now: now, words: words)
        }
        let latest = WidgetOverviewPlan.readingKind(id).map { kind in
            snapshot.extras?.readings?.first { $0.id == kind }?.latest
                ?? snapshot.latestMeasurement.flatMap { $0.kindRaw == kind ? $0 : nil }
        } ?? snapshot.latestMeasurement
        return readingSlot(id, latest, title: title, now: now, words: words)
    }

    private static func moodSlot(_ snapshot: WatchSnapshot, now: Date, words: WatchWidgetWords) -> WatchOverviewSlot {
        let id = WidgetOverviewPlan.mood
        // The phone sends the mood of its day; after midnight it is no mood of today.
        guard let score = snapshot.recentMoodScore, !snapshot.isStaleForToday(now: now, calendar: words.calendar) else {
            return WatchOverviewSlot(
                id: id, face: .log(WidgetValueChoice.moodNeutral), link: WatchRoute.mood.url,
                spoken: .make(name: words.mood, parts: [words.noValue])
            )
        }
        return WatchOverviewSlot(
            id: id, face: .mood(score), link: WatchRoute.mood.url,
            spoken: .make(name: words.mood, parts: [words.moodLevel(score), words.today])
        )
    }

    private static func readingSlot(
        _ id: String, _ latest: WatchSnapshot.LatestMeasurement?, title: (name: String, symbol: String), now: Date, words: WatchWidgetWords
    ) -> WatchOverviewSlot {
        guard let latest else {
            // A chosen reading that is away says so with its own symbol and
            // never turns into another one.
            let isChosen = id != WidgetOverviewPlan.latest
            return WatchOverviewSlot(
                id: id,
                face: .reading(isChosen ? WidgetReadingContent(
                    kindRaw: "", title: title.name, symbol: title.symbol, value: WidgetRingContent.missing, unit: "", taken: words.noValue
                ) : nil),
                link: isChosen ? WidgetOverviewPlan.readingKind(id).flatMap { WatchRoute.value($0).url } : WatchRoute.measure(nil).url,
                spoken: .make(name: title.name, parts: [isChosen ? words.noValue : words.noMeasurements])
            )
        }
        let content = WatchWidgetContent.reading(latest, now: now, words: words)
        return WatchOverviewSlot(
            id: id, face: .reading(content), link: WatchRoute.value(latest.kindRaw).url,
            spoken: content?.spoken ?? .make(name: title.name, parts: [])
        )
    }
}

// MARK: - Drawing

/// One round slot.
struct WatchOverviewCell: View {
    @Environment(\.redactionReasons) private var redaction
    let slot: WatchOverviewSlot

    var body: some View {
        switch slot.face {
        case let .ring(content):
            WidgetSmallRing(content: content, form: .cell, surface: .overview)
        case let .reading(content):
            WidgetReadingBlock(content: content, emptyText: slot.spoken.full, form: .circular, surface: .overview)
        case let .mood(score):
            // The face is the value, so a hidden one shows none.
            circle {
                Image(systemName: redaction.contains(.privacy) ? WidgetValueChoice.moodNeutral : WidgetValueChoice.moodSymbol(score))
                    .font(.title2)
                    .widgetLayer(.statusSymbol, in: .overview)
            }
        case let .log(symbol):
            circle {
                VStack(spacing: 0) {
                    if symbol != "plus" {
                        Image(systemName: symbol).font(.caption2).widgetLayer(.headerIcon, in: .overview)
                    }
                    Image(systemName: "plus").font(WidgetBlockFont.circleValue).widgetLayer(.actionButton, in: .overview)
                }
            }
        }
    }

    private func circle(@ViewBuilder _ content: () -> some View) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            content()
        }
        .widgetSpoken(slot.spoken)
    }
}

/// The whole rectangle. The system lays the slots out and cuts them round;
/// fewer than three stand in the middle.
struct WatchOverviewBlock: View {
    let content: WatchOverviewContent

    var body: some View {
        #if os(watchOS)
            AccessoryWidgetGroup {
                WatchOverviewTitle(content: content)
            } content: {
                ForEach(content.slots) { slot in
                    if let link = slot.link {
                        Link(destination: link) { WatchOverviewCell(slot: slot) }
                    } else {
                        WatchOverviewCell(slot: slot)
                    }
                }
            }
            .accessoryWidgetGroupStyle(.circular)
        #endif
    }
}

struct WatchOverviewTitle: View {
    let content: WatchOverviewContent

    var body: some View {
        Text(verbatim: content.title)
            .lineLimit(1)
            .minimumScaleFactor(WidgetRingFont.rectangleMinimumScale)
            .privacySensitive(content.isTitlePrivate)
            // The dose slot says the same sentence.
            .accessibilityHidden(content.slots.contains { WatchOverviewContent.doseSlots.contains($0.id) })
    }
}
