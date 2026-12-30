import Foundation

/// **"My value" (#369): what the widget can show, on the iPhone and on the
/// Watch.** The ids are what a placed widget stores, so they never change: a
/// metric is its `MetricKind` raw value, a metric of the person's own carries
/// a prefix. Foundation only; both devices compile this one file.
enum WidgetValueChoice {
    /// "Last recorded", what a widget without a choice shows.
    static let latest = "latest"
    static let mood = "mood"
    /// Glyph of a metric the person defined.
    static let ownSymbol = "slider.horizontal.3"
    static let latestSymbol = "clock.arrow.circlepath"
    static let emptySymbol = "waveform.path.ecg"
    /// A mood that was not logged, and a hidden one.
    static let moodNeutral = "face.smiling"

    private static let ownPrefix = "own:"

    static func own(_ metricID: String) -> String {
        ownPrefix + metricID
    }

    /// The metric's id for a choice of the person's own, else `nil`.
    static func ownID(_ choice: String) -> String? {
        guard choice.hasPrefix(ownPrefix) else { return nil }
        let id = String(choice.dropFirst(ownPrefix.count))
        return id.isEmpty ? nil : id
    }

    /// The person wrote the name themselves, so it is as private as the value.
    static func isNamePrivate(_ choice: String) -> Bool {
        choice.hasPrefix(ownPrefix)
    }

    /// The module a choice belongs to (its key on the wire), if one can switch
    /// it off. The Watch has no `ModuleKey`, so the sets of
    /// `ModuleKey.dashboardMetricKinds` stand here once more; a test keeps the
    /// two equal.
    static func module(of choice: String) -> String? {
        moduleKinds.first { $0.value.contains(choice) }?.key
    }

    static let moduleKinds: [String: Set<String>] = [
        "mood": [mood],
        "sleep": ["sleep", "breathingDisturbances"],
        "glucose": ["glucose", "bloodKetones", "insulinDelivery"],
        "recovery": ["cardioRecovery", "sixMinuteWalkTestDistance", "stairAscentSpeed", "stairDescentSpeed", "hrvRMSSD"]
    ]

    // MARK: The list

    /// The headings of the list, in their order.
    enum Group: String, CaseIterable, Sendable {
        case body, restAndMood, own
    }

    static func group(of choice: String) -> Group {
        if isNamePrivate(choice) { return .own }
        return choice == mood || choice.hasPrefix("sleep") ? .restAndMood : .body
    }

    /// The readings under their headings, in the one order both devices use
    /// (``WidgetValueCatalog``). A heading without a reading is left out.
    static func grouped<Item>(_ items: [Item], id: (Item) -> String) -> [(group: Group, items: [Item])] {
        let ordered = WidgetValueCatalog.ordered(items, kindRaw: id)
        return Group.allCases
            .map { group in (group, ordered.filter { self.group(of: id($0)) == group }) }
            .filter { !$0.1.isEmpty }
    }

    // MARK: Mood

    /// The face of a mood, 1 to 5. Drawn in the widget's own tone.
    static func moodSymbol(_ score: Int) -> String {
        switch max(1, min(5, score)) {
        case 1: "face.dashed"
        case 2: "cloud.rain"
        case 3: "minus.circle"
        case 4: "face.smiling"
        default: "face.smiling.inverse"
        }
    }
}

/// "How should it look?"
enum WidgetValueLook: String, CaseIterable, Sendable {
    /// The trend where the size has room for it.
    case automatic
    case valueOnly
    /// The trend in every size that can hold one.
    case withTrend
}

/// "When tapped"
enum WidgetValueTap: String, CaseIterable, Sendable {
    case log, view
}
