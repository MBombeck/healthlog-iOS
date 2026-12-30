import Foundation

// MARK: - Where a control, a widget or a link leads (#371)

/// A place in the watch app. Every way in from outside goes through this one
/// type: a control, the Action button, a complication, a Smart Stack card. The
/// one place that writes these links and reads them.
public enum WatchRoute: Hashable, Sendable {
    case medications
    case mood
    /// The Log page, or one entry on it: `healthlog://measure?kind=weight`.
    case measure(WatchMeasurementKind?)
    /// The page of one reading, by its kind (#369).
    case value(String)
    /// The page of one ring, whose link is the phone's (``WidgetRingKind/link``,
    /// #370). The medications have a page of their own and are no ring here.
    case ring(WidgetRingKind)

    public init?(url: URL) {
        let part = url.pathComponents.first { $0 != "/" }
        switch url.host() {
        case "score":
            guard let kind = part.flatMap(WidgetRingKind.init(rawValue:)) else { return nil }
            self = kind == .medications ? .medications : .ring(kind)
            return
        case "cycle":
            self = .ring(.cycle)
            return
        case "value":
            guard let part, !part.isEmpty else { return nil }
            self = .value(part)
            return
        default: break
        }
        switch WatchDeepLinkTarget(url: url) {
        case .medications: self = .medications
        case .mood: self = .mood
        // A kind this build does not know leads to the list, not nowhere.
        case .measure: self = .measure(Self.kind(in: url, part: part))
        case nil: return nil
        }
    }

    public var url: URL? {
        switch self {
        case .medications: URL(string: "healthlog://medications")
        case .mood: URL(string: "healthlog://mood")
        case let .measure(kind): URL(string: "healthlog://measure" + (kind.map { "?\(Self.kindItem)=\($0.rawValue)" } ?? ""))
        case let .value(id): id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
            .flatMap { URL(string: "healthlog://value/\($0)") }
        case let .ring(kind): kind.link
        }
    }

    private static let kindItem = "kind"

    /// `measure?kind=weight`, and `measure/weight` of an older widget.
    private static func kind(in url: URL, part: String?) -> WatchMeasurementKind? {
        let item = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == kindItem }?.value
        return (item ?? part).flatMap(WatchMeasurementKind.init(rawValue:))
    }
}

/// One opened entry on the Log page. It goes on for as long as it is the one
/// meant, and no longer: a number dialled this morning is not this evening's
/// reading, and it is saved with the time of the tap.
public struct WatchEntryVisit: Hashable, Sendable {
    /// How long an open entry is still the one meant after it was opened or
    /// its number was last changed.
    public static let resumedFor: TimeInterval = 5 * 60

    public let kind: WatchMeasurementKind
    public let openedAt: Date

    public init(kind: WatchMeasurementKind, openedAt: Date) {
        self.kind = kind
        self.openedAt = openedAt
    }

    /// The Log page's path once `route` was opened from outside. `dialledAt`
    /// is when the open entry's number was last changed, `nil` while it is
    /// empty.
    public static func path(
        _ path: [WatchEntryVisit], dialledAt: Date?, opening route: WatchRoute, at now: Date
    ) -> [WatchEntryVisit] {
        let current = path.last.map { isCurrent(dialledAt ?? $0.openedAt, at: now) } ?? false ? path : []
        // Without a kind the page stays as it is, a current entry included.
        guard case let .measure(kind?) = route, current.last?.kind != kind else { return current }
        return [WatchEntryVisit(kind: kind, openedAt: now)]
    }

    /// The Log page's path once the app came back to the front. An empty entry
    /// stays, however long the cuff took: it holds no number that could be
    /// saved by mistake.
    public static func path(_ path: [WatchEntryVisit], dialledAt: Date?, returningAt now: Date) -> [WatchEntryVisit] {
        dialledAt.map { isCurrent($0, at: now) } ?? true ? path : []
    }

    private static func isCurrent(_ date: Date, at now: Date) -> Bool {
        (0 ... resumedFor).contains(now.timeIntervalSince(date))
    }
}

// MARK: - The last reading, to enter faster (#371)

/// The last reading of a kind, from the phone or just entered on the wrist.
public struct WatchLastReading: Sendable, Equatable {
    /// As the phone shows it: "128/82".
    public let valueText: String
    public let unit: String
    public let recordedAt: Date
    /// The number in the unit the server stores, `nil` when the phone sent
    /// only its text.
    public let canonical: Double?

    /// "128/82", with its unit only when the entry is dialled in another one.
    /// The entry already names its own.
    public func text(enteredIn entryUnit: String) -> String {
        unit.isEmpty || unit == entryUnit ? valueText : "\(valueText) \(unit)"
    }
}

public extension WatchSnapshot {
    /// The last reading of `kind`: the phone's, or a newer one the wrist sent
    /// that the phone's data does not have yet. Without it the entry named
    /// yesterday's reading while the list above it said "Sending…".
    func lastReading(
        of kind: WatchMeasurementKind, sent log: WatchMeasurementLog, units: WatchEntryUnits, at now: Date
    ) -> WatchLastReading? {
        let phone = lastReading(of: kind)
        let own = log.entries.filter { counts($0, at: now) }.compactMap { entry -> WatchLastReading? in
            // A blood pressure with its pulse is a reading of both kinds.
            guard let capture = entry.action.kind.measurementCaptures.first(where: { $0.kind == kind }) else { return nil }
            let at = entry.action.tappedAt
            let sent = WatchActionKind.logMeasurement(kind: kind, value: capture.value, secondary: capture.secondary, at: at)
            return units.readingText(sent).map {
                WatchLastReading(valueText: $0, unit: units.suffix(of: kind), recordedAt: at, canonical: capture.value)
            }
        }
        return ([phone].compactMap(\.self) + own).max { $0.recordedAt < $1.recordedAt }
    }

    /// Whether a reading sent from the wrist is still known here only. One
    /// that failed is no reading. A saved one counts while the list shows it
    /// and until the phone sent data from after its answer: from then on the
    /// phone knows, also when it was deleted there.
    private func counts(_ entry: WatchMeasurementLog.Entry, at now: Date) -> Bool {
        switch entry.state {
        case .failed: false
        case .pending, .queued: true
        case .saved:
            now.timeIntervalSince(entry.action.tappedAt) < WatchMeasurementLog.savedVisibleFor
                || entry.answeredAt.map { generatedAt <= $0 } ?? false
        }
    }

    /// The last reading of `kind` the phone sent.
    func lastReading(of kind: WatchMeasurementKind) -> WatchLastReading? {
        let reading = extras?.readings?.first { $0.id == kind.rawValue }
        guard let latest = reading?.latest ?? latestMeasurement.flatMap({ $0.kindRaw == kind.rawValue ? $0 : nil }),
              latest.formattedValue != WatchMeasureFormat.noValue else { return nil }
        // The last point of the line is the same reading as a number. A point
        // of another time is not.
        let point = reading?.trend.last.flatMap { abs($0.at.timeIntervalSince(latest.recordedAt)) < 1 ? $0.value : nil }
        return WatchLastReading(
            valueText: latest.formattedValue, unit: latest.unit, recordedAt: latest.recordedAt, canonical: point
        )
    }
}

public extension WatchEntryUnits {
    /// Where the crown stands before it is turned. Weight changes little from
    /// day to day, so it stands at the last one: 95 kg are no longer 250
    /// steps away from 70. Every other kind keeps its fixed start, because a
    /// last blood pressure or glucose must never look like today's. None of
    /// these is a reading: what nobody dialled is never sent
    /// (``WatchDialledValue``).
    func start(of kind: WatchMeasurementKind, last: WatchLastReading?) -> Double {
        switch kind {
        case .bloodPressure: return bloodPressure.systolicDefault
        case .glucose: return glucose.entryDefault
        case .pulse: return WatchBloodPressureEntry.pulseStart
        case .weight:
            guard let kilograms = last?.canonical, kilograms.isFinite else { return weight.entryDefault }
            let start = WatchMeasureFormat.snapped(weight.displayed(fromKg: kilograms), step: weight.entryStep)
            return weight.entryRange.contains(start) ? start : weight.entryDefault
        }
    }
}

// MARK: - Double tap (#371)

public extension WatchSnapshot {
    /// The dose a double tap on the medication page asks about: the one the
    /// dose widget names, else the first open one of the list. It only opens
    /// the choice; nothing is ever booked by the gesture.
    func doseForGesture(among open: [Dose], now: Date, calendar: Calendar = .current, tracker: WatchDoseTracker) -> Dose? {
        let named = doseFrame(at: now, calendar: calendar, tracker: tracker).dose
        return open.first { $0.id == named?.id } ?? open.first
    }
}
