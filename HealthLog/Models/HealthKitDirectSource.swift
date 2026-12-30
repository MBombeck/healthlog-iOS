import Foundation

/// #300: an app whose readings of some kinds reach HealthLog without Apple
/// Health, because the account has that service connected directly. Its copies
/// in Apple Health are left out, or a weighing would arrive twice.
///
/// One entry of `skipBundles` on `GET /api/integrations/healthkit`. This type
/// is the only place that knows the wire form, which the server has not fixed
/// yet (planned for 1.51.0 behind ``capability``). An entry needs an app, the
/// HealthKit types and the instant from which the connection delivers. A
/// plain bundle id alone is not enough and is ignored: without the types a
/// kind the connection does not carry would be lost, and without the instant
/// everything before it.
public struct HealthKitDirectSource: Codable, Sendable, Equatable {
    static let capability = "apple-health.skip-bundles"

    public let bundleID: String
    /// HealthKit identifiers, e.g. `HKQuantityTypeIdentifierBodyMass`.
    public let types: [String]
    /// The connection delivers readings from here on.
    public let since: Date
    /// The connection delivered up to here and has stopped. Optional: with it
    /// exactly what came later is sent. Without it the entry simply
    /// disappears, and the app has to assume how far the connection got
    /// (``HealthKitDirectSourceState/handoverMargin``).
    public let until: Date?

    public init(bundleID: String, types: [String], since: Date, until: Date? = nil) {
        self.bundleID = bundleID
        self.types = types
        self.since = since
        self.until = until
    }

    private enum CodingKeys: String, CodingKey {
        case bundleID = "bundleId"
        case types, since, until
    }

    /// What the server says now. `nil` when that is not known: it could not be
    /// asked, nothing is known about it yet, or it has the feature and sent no
    /// readable list. The last list then stays, for only a list without the
    /// entry says that a connection is gone. A server that does not have the
    /// feature connects nothing directly as far as this app is concerned.
    static func answer(
        defaults: UserDefaults = .standard,
        version: () async -> ServerVersionInfo? = { nil },
        fetch: () async throws -> HealthKitDirectSourceList?
    ) async -> HealthKitDirectSourceList? {
        if defaults.string(forKey: KnownServerVersion.defaultsKey) == nil, let info = await version() {
            // A sign-in asks for it too; the first pass does not wait for that.
            KnownServerVersion.record(info, defaults: defaults)
        }
        guard defaults.string(forKey: KnownServerVersion.defaultsKey) != nil else { return nil }
        guard KnownServerVersion.hasCapability(capability, defaults: defaults) else { return HealthKitDirectSourceList(sources: []) }
        return try? await fetch()
    }

    // MARK: - Per type

    /// The spans to leave out for one HealthKit type, by ``key(_:)``.
    static func windows(for typeIdentifier: String, in sources: [HealthKitDirectSource]) -> [String: HealthKitDirectWindow] {
        var windows: [String: HealthKitDirectWindow] = [:]
        for source in sources where source.covers(typeIdentifier) {
            guard let key = key(source.bundleID) else { continue }
            let window = HealthKitDirectWindow(since: source.since, until: source.until)
            // Two entries for one app and type: the narrower claim counts.
            windows[key] = windows[key].map { $0.intersection(window) } ?? window
        }
        return windows.filter { !$0.value.isEmpty }
    }

    /// Systolic and diastolic are two types and one reading: an entry that
    /// names only one of them would leave half a blood pressure behind.
    private func covers(_ typeIdentifier: String) -> Bool {
        guard types.contains(typeIdentifier) else { return false }
        return !Self.bloodPressure.contains(typeIdentifier) || Self.bloodPressure.isSubset(of: types)
    }

    private static let bloodPressure: Set<String> = [
        "HKQuantityTypeIdentifierBloodPressureSystolic",
        "HKQuantityTypeIdentifierBloodPressureDiastolic"
    ]

    /// The form a bundle id is compared in. `nil` for Apple's own: no
    /// connection replaces what the iPhone and the Watch record, so an entry
    /// that names them is a mistake and leaves nothing out.
    static func key(_ bundleID: String?) -> String? {
        guard let bundle = HealthKitSampleDetails.bundleID(bundleID)?.lowercased(),
              !bundle.hasPrefix("com.apple.") else { return nil }
        return bundle
    }
}

/// `skipBundles` as this build could read it.
public struct HealthKitDirectSourceList: Sendable, Equatable {
    public var sources: [HealthKitDirectSource]
    /// Apps (``HealthKitDirectSource/key(_:)``) with an entry this build cannot
    /// read. They are still listed, so what is known about them stays.
    var unreadableApps: Set<String> = []
    /// `false`: an entry did not even name its app, so no missing app counts as
    /// gone.
    var namesEveryApp = true

    public init(sources: [HealthKitDirectSource]) {
        self.sources = sources
    }

    /// `nil` when the field is missing, null or not a list.
    init?<Key: CodingKey>(from container: KeyedDecodingContainer<Key>, forKey key: Key) {
        guard let entries = try? container.decodeIfPresent([Entry].self, forKey: key) else { return nil }
        self.init(sources: entries.compactMap(\.source))
        for entry in entries where entry.source == nil {
            if let app = entry.app {
                unreadableApps.insert(app)
            } else {
                namesEveryApp = false
            }
        }
    }

    /// Whether `app`, absent from the readable entries, may still be connected.
    func mayStillList(_ app: String) -> Bool {
        !namesEveryApp || unreadableApps.contains(app)
    }

    private struct Entry: Decodable {
        let source: HealthKitDirectSource?
        let app: String?

        private enum CodingKeys: String, CodingKey {
            case bundleID = "bundleId"
        }

        init(from decoder: any Decoder) throws {
            source = try? HealthKitDirectSource(from: decoder)
            let named = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .bundleID)
            let plain = try? decoder.singleValueContainer().decode(String.self)
            app = HealthKitDirectSource.key(named ?? plain)
        }
    }
}

/// A span of time, both ends included; no end means "until further notice".
struct HealthKitDirectWindow: Codable, Sendable, Equatable {
    var since: Date
    var until: Date?

    var isEmpty: Bool {
        until.map { $0 < since } ?? false
    }

    func contains(_ date: Date) -> Bool {
        date >= since && (until.map { date <= $0 } ?? true)
    }

    func intersection(_ other: HealthKitDirectWindow) -> HealthKitDirectWindow {
        let ends = [until, other.until].compactMap(\.self)
        return HealthKitDirectWindow(since: max(since, other.since), until: ends.min())
    }
}

/// What the phone left out of one HealthKit type, and what it still owes.
///
/// Kept beside the type's cursor, one record per account. The rule: a reading
/// that was left out and that the connection cannot be trusted to have brought
/// is owed, and stays owed until the server has it. So a change of the list
/// never drops anything, it only turns left-out spans into ``gaps``.
struct HealthKitDirectSourceState: Codable, Sendable, Equatable {
    static let formatVersion = 1
    /// How far before the last answer that still listed an app its readings are
    /// sent when the entry disappears without an `until`. The server lists an
    /// app only while the connection delivers, so what is older arrived. A
    /// week, like `HealthSampleSplitPolicy.replayMargin`.
    static let handoverMargin: TimeInterval = 7 * 86400

    struct Rule: Codable, Sendable, Equatable {
        var window: HealthKitDirectWindow
        /// Start of the oldest reading left out under this rule. `nil`: none
        /// was, and nothing is owed when the rule goes.
        var earliestSkipped: Date?
        /// When an answer last listed the app.
        var seenAt: Date
    }

    /// Readings of one app to send after all. Walked newest first; `end`
    /// moves back as pages land.
    struct Gap: Codable, Sendable, Equatable {
        let app: String
        let start: Date
        /// `nil`: up to now.
        var end: Date?
        var endInclusive = true
    }

    var version = Self.formatVersion
    var rules: [String: Rule] = [:]
    var gaps: [Gap] = []
    /// The person deleted everything on the server at this instant, what the
    /// connection had brought included. No connection stands in for a reading
    /// from before it.
    var resetAt: Date?

    var isEmpty: Bool {
        rules.isEmpty && gaps.isEmpty
    }

    func leavesOut(app: String?, start: Date) -> Bool {
        guard let app else { return false }
        return rules[app]?.window.contains(start) ?? false
    }

    /// Remembers that a reading was left out. Before the cursor passes it.
    mutating func noteLeftOut(app: String, start: Date) {
        guard var rule = rules[app] else { return }
        rule.earliestSkipped = min(rule.earliestSkipped ?? start, start)
        rules[app] = rule
    }

    /// Takes the server's current windows for this type. `mayStillList` names
    /// the apps whose absence from `windows` proves nothing.
    mutating func apply(
        _ windows: [String: HealthKitDirectWindow],
        at now: Date,
        mayStillList: (String) -> Bool = { _ in false }
    ) {
        let windows = windows.mapValues(sinceReset)
        for (app, rule) in rules.sorted(by: { $0.key < $1.key }) {
            // Where the readings start that the connection may not have brought.
            // A connection that has ended brought everything up to its end.
            let ended = rule.window.until.map { $0 <= rule.seenAt } ?? false
            let uncertain = ended
                ? nil
                : rule.earliestSkipped.map { max($0, min(rule.seenAt, now).addingTimeInterval(-Self.handoverMargin)) }
            guard let window = windows[app] else {
                if mayStillList(app) { continue }
                owe(app, from: uncertain, end: rule.window.until, inclusive: true)
                rules[app] = nil
                continue
            }
            var next = Rule(window: window, earliestSkipped: rule.earliestSkipped, seenAt: now)
            if window != rule.window, let earliest = rule.earliestSkipped {
                owe(app, from: uncertain, end: window.since, inclusive: false)
                if let until = window.until, rule.window.until.map({ $0 > until }) ?? true {
                    owe(app, from: max(earliest, until), end: rule.window.until, inclusive: true)
                }
                // Something inside the new window may have been left out too.
                let inside = max(earliest, window.since)
                next.earliestSkipped = window.contains(inside) ? inside : nil
            }
            rules[app] = window.isEmpty ? nil : next
        }
        for (app, window) in windows where rules[app] == nil && !window.isEmpty {
            rules[app] = Rule(window: window, seenAt: now)
        }
    }

    /// The record after "Daten zurücksetzen": the type is read again from the
    /// start, so nothing is owed, and a connection counts from here on.
    func afterReset(at now: Date) -> Self {
        var next = Self(resetAt: now)
        next.rules = rules.mapValues { Rule(window: next.sinceReset($0.window), seenAt: $0.seenAt) }
            .filter { !$0.value.window.isEmpty }
        return next
    }

    private func sinceReset(_ window: HealthKitDirectWindow) -> HealthKitDirectWindow {
        guard let resetAt else { return window }
        return HealthKitDirectWindow(since: max(window.since, resetAt), until: window.until)
    }

    private mutating func owe(_ app: String, from start: Date?, end: Date?, inclusive: Bool) {
        guard let start else { return }
        if let end, end < start || (end == start && !inclusive) { return }
        gaps.append(Gap(app: app, start: start, end: end, endInclusive: inclusive))
    }

    /// A page of `gap` landed: `end` is where the next one starts. A walk that
    /// reached the start owes nothing any more.
    mutating func settle(_ gap: Gap, reachedBack end: Date, inclusive: Bool) {
        guard let index = gaps.firstIndex(of: gap) else { return }
        if end < gap.start || (end == gap.start && !inclusive) {
            gaps.remove(at: index)
        } else {
            gaps[index].end = end
            gaps[index].endInclusive = inclusive
        }
    }
}

/// Whether the list was ever read for an account. Until then the history of the
/// types a connection may bring waits, or a new installation would send years
/// of readings that are already there. At most ``patience``: a server that
/// cannot answer never keeps the readings away for good.
struct HealthKitDirectAnswerRecord: Codable, Sendable, Equatable {
    static let patience: TimeInterval = 24 * 3600

    var answered = false
    var waitingSince: Date?

    func historyWaits(at now: Date) -> Bool {
        guard !answered else { return false }
        guard let waitingSince else { return true }
        return (0 ..< Self.patience).contains(now.timeIntervalSince(waitingSince))
    }
}
