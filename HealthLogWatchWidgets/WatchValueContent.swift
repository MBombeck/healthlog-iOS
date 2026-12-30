import SwiftUI
import WidgetKit

// Fills the shared reading block for "My value" (#369). Pure, so the
// tests draw what the face shows.

extension WatchWidgetWords {
    private func word(_ key: String.LocalizationValue) -> String {
        String(localized: key, bundle: bundle, locale: locale)
    }

    var latestValue: String {
        word("widget.metric.latest")
    }

    var measurement: String {
        word("widget.latest_measurement.header")
    }

    var mood: String {
        word("widget.mood.header")
    }

    var ownMetric: String {
        word("widget.value.own_name")
    }

    var noValue: String {
        word("widget.value.none")
    }

    var switchedOff: String {
        word("widget.value.off")
    }

    /// The words of the watch app's own picker.
    func moodLevel(_ score: Int) -> String {
        switch max(1, min(5, score)) {
        case 1: word("watch.overview.mood.1")
        case 2: word("watch.overview.mood.2")
        case 3: word("watch.overview.mood.3")
        case 4: word("watch.overview.mood.4")
        default: word("watch.overview.mood.5")
        }
    }

    /// The four kinds people pick first, for a snapshot that does not name them.
    func kindName(_ kindRaw: String) -> String? {
        WatchMeasurementKind(rawValue: kindRaw).map(kindName)
    }

    func kindName(_ kind: WatchMeasurementKind) -> String {
        switch kind {
        case .bloodPressure: bloodPressure
        case .weight: word("Weight")
        case .glucose: word("Glucose")
        case .pulse: word("Pulse")
        }
    }
}

/// Name and symbol of a choice, also while its reading is not at hand.
struct WatchValueName {
    let title: String
    let symbol: String

    init(choice: String, snapshot: WatchSnapshot?, words: WatchWidgetWords = .init()) {
        let known = snapshot?.valueName(of: choice)
        switch choice {
        case WidgetValueChoice.latest:
            title = words.latestValue
            symbol = WidgetValueChoice.latestSymbol
        case WidgetValueChoice.mood:
            title = words.mood
            symbol = WidgetValueChoice.moodSymbol(4)
        case let own where WidgetValueChoice.isNamePrivate(own):
            title = known?.title ?? words.ownMetric
            symbol = WidgetValueChoice.ownSymbol
        default:
            title = known?.title ?? words.kindName(choice) ?? words.measurement
            symbol = known?.symbol ?? WidgetValueChoice.emptySymbol
        }
    }
}

/// One value as the blocks show it, or what they say without one.
struct WatchValueGlance {
    let content: WidgetReadingContent?
    let empty: WidgetReadingEmpty
    let trend: [WatchReading.Point]
    let look: WidgetValueLook

    init(
        snapshot: WatchSnapshot?, choice: String?, look: WidgetValueLook = .automatic, now: Date, words: WatchWidgetWords = .init()
    ) {
        self.look = look
        let general = choice.flatMap { WidgetValueChoice.isNamePrivate($0) ? words.ownMetric : nil }
        let state = snapshot?.value(for: choice) ?? .missing
        if let choice {
            let name = WatchValueName(choice: choice, snapshot: snapshot, words: words)
            empty = WidgetReadingEmpty(
                text: state == .switchedOff ? words.switchedOff : words.noValue, title: name.title, symbol: name.symbol,
                generalTitle: general
            )
        } else {
            empty = WidgetReadingEmpty(text: words.noMeasurements)
        }
        guard case let .reading(reading) = state else {
            content = nil
            trend = []
            return
        }
        var latest = reading.latest
        // The mood travels as its level; the words are this widget's own.
        if latest.kindRaw == WidgetValueChoice.mood, let score = Int(latest.formattedValue) {
            latest = .init(
                kindRaw: latest.kindRaw, title: words.mood, formattedValue: words.moodLevel(score), unit: "",
                symbol: WidgetValueChoice.moodSymbol(score), recordedAt: latest.recordedAt
            )
        }
        var content = WatchWidgetContent.reading(latest, now: now, words: words)
        content?.generalTitle = general
        content?.symbolIsValue = latest.kindRaw == WidgetValueChoice.mood
        self.content = content
        // The wearer's own reading brings its line; the last one of all keeps
        // the look it had, unless the line was asked for.
        let drawsTrend = switch look {
        case .automatic: choice != nil
        case .valueOnly: false
        case .withTrend: true
        }
        trend = drawsTrend && reading.trend.count >= 2 ? reading.trend : []
    }
}

/// "My value" in one of its sizes. The widget and the tests draw this one view.
struct WatchValueBlock: View {
    let glance: WatchValueGlance
    let form: WidgetReadingForm

    var body: some View {
        WidgetReadingBlock(content: glance.content, empty: glance.empty, form: form, surface: .watchLatestMeasurement) {
            if !glance.trend.isEmpty {
                WidgetTrendLine(points: glance.trend.map { (at: $0.at, value: $0.value) }, lineWidth: 1.5, surface: .watchLatestMeasurement)
                    .frame(width: WidgetMetrics.accessoryTrendWidth, height: WidgetMetrics.accessoryTrendHeight)
            }
        }
    }
}
