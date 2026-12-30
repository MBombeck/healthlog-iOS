import Foundation

/// One slot of "My overview" (#370, #379), with its words ready to paint.
struct WidgetOverviewSlot: Identifiable, Equatable, Sendable {
    enum Lead: Equatable, Sendable {
        case symbol(String)
        case ring(WidgetRingItem)
    }

    /// What the large size offers at the end of the line.
    enum Action: Equatable, Sendable {
        /// Records the open dose, as in the next-dose widget.
        case take
        /// Opens the capture flow.
        case log
    }

    let id: String
    let lead: Lead
    let name: String
    /// A medication's name is private, the name of a metric is not.
    var isNamePrivate = false
    /// `nil` draws the short bar.
    let value: String?
    /// The line under the value.
    let detail: String?
    /// The line under the name in the large size, where the value stands at
    /// the end of the line: "yesterday, mmHg".
    let rowDetail: String?
    var action: Action?
    let link: URL?
    let spoken: WidgetSpokenLabel

    /// A ring as a slot: its own name, number and page.
    init(ring: WidgetRingItem) {
        id = ring.id
        lead = .ring(ring)
        name = ring.name
        value = ring.value
        detail = ring.detail
        rowDetail = ring.detail
        link = ring.kind.link
        spoken = ring.spoken
    }

    init(
        id: String,
        symbol: String,
        name: String,
        isNamePrivate: Bool = false,
        value: String?,
        detail: String?,
        rowDetail: String? = nil,
        action: Action? = nil,
        link: URL?
    ) {
        self.id = id
        lead = .symbol(symbol)
        self.name = name
        self.isNamePrivate = isNamePrivate
        self.value = value
        self.detail = detail
        self.rowDetail = rowDetail ?? detail
        self.action = action
        self.link = link
        spoken = .make(name: name, parts: [value, rowDetail ?? detail])
    }

    var ring: WidgetRingItem? {
        if case let .ring(item) = lead { item } else { nil }
    }
}

/// What "My overview" can show and how the large size arranges it. The ids
/// are what a placed widget stores, so they never change.
enum WidgetOverviewPlan {
    static let dose = "dose"
    static let latest = "latest"
    static let mood = "mood"
    static let log = "log"
    static let steps = WidgetRingKind.steps.rawValue
    private static let readingPrefix = "reading:"

    /// The capture flow, for the log slot.
    static var captureLink: URL? {
        URL(string: "healthlog://capture")
    }

    static func reading(_ kindRaw: String) -> String {
        readingPrefix + kindRaw
    }

    /// The metric of a reading slot, or `nil` for any other slot.
    static func readingKind(_ id: String) -> String? {
        id.hasPrefix(readingPrefix) ? String(id.dropFirst(readingPrefix.count)) : nil
    }

    /// The slots of a widget nobody has set up: the next dose, the last
    /// reading and the health score, and in the larger sizes what else Home
    /// shows. The rings are the ones of the Home row.
    static func defaults(maximum: Int, homeRings: [WidgetRingKind], hasSteps: Bool, isMoodOn: Bool, isMedicationOn: Bool) -> [String] {
        let rings = homeRings.map(\.rawValue)
        let first = (isMedicationOn ? [dose] : []) + [latest] + [rings.first ?? WidgetRingKind.health.rawValue]
        let more = Array(rings.dropFirst()) + (hasSteps ? [steps] : []) + (isMoodOn ? [mood] : []) + [log]
        return Array((first + more).prefix(maximum))
    }

    /// The large size: two or three rings stand in a row of their own at the
    /// top, everything else in lines under it. With one ring, or more than
    /// three lines left over, every slot is a line.
    static func arrange(_ slots: [WidgetOverviewSlot]) -> (rings: [WidgetRingItem], lines: [WidgetOverviewSlot]) {
        let rings = Array(slots.compactMap(\.ring).prefix(3))
        let onTop = Set(rings.map(\.id))
        let lines = slots.filter { !onTop.contains($0.id) }
        guard rings.count > 1, lines.count <= 3 else { return ([], slots) }
        return (rings, lines)
    }
}

extension WidgetReadingAge {
    /// The day of a reading as a word: "today", "yesterday", then its date.
    static func day(for recordedAt: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let date = min(recordedAt, now)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        guard days > 1 else {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.dateTimeStyle = .named
            return formatter.localizedString(from: DateComponents(day: -days))
        }
        // An older one never carries a clock time, so its day is all there is.
        return text(for: date, now: now, calendar: calendar, locale: locale) { _ in "" }
    }
}
