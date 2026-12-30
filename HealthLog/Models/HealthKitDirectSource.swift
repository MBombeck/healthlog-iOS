import Foundation

/// #300: an app whose readings of some kinds reach HealthLog without Apple
/// Health, because the account has that service connected directly. Its copies
/// in Apple Health are left out, or a weighing would arrive twice.
///
/// One entry of `skipBundles` on `GET /api/integrations/healthkit` (server
/// 1.51.0, ``capability``). This type is the only place that knows the wire
/// form. An entry is one stretch of time in which the connection delivered:
/// the app, the HealthKit types and the instant of the first reading. After a
/// fault the same app and type appear again with a later stretch, and the old
/// one stays. A plain bundle id alone is not enough and is ignored: without
/// the types a kind the connection does not carry would be lost, and without
/// the instant everything before it.
public struct HealthKitDirectSource: Codable, Sendable, Equatable {
    static let capability = "apple-health.skip-bundles"

    public let bundleID: String
    /// HealthKit identifiers, e.g. `HKQuantityTypeIdentifierBodyMass`.
    public let types: [String]
    /// The first reading the connection brought. Never moves.
    public let since: Date
    /// The last reading it brought before it stopped; `nil` while it delivers.
    /// Never moves once it is there.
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
    /// entry says that it is gone. A server that does not have the feature
    /// says nothing about its connections
    /// (``HealthKitDirectSourceList/isUnsupported``).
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
        guard KnownServerVersion.hasCapability(capability, defaults: defaults) else { return .unsupported }
        return try? await fetch()
    }

    // MARK: - Per type

    /// The stretches to leave out for one HealthKit type, by ``key(_:)``.
    ///
    /// Systolic and diastolic are two types and one reading: each is left out
    /// only while the connection brought both, whether one entry names the two
    /// or each has its own. Else half a blood pressure would stay behind.
    static func windows(for typeIdentifier: String, in sources: [HealthKitDirectSource]) -> [String: [HealthKitDirectWindow]] {
        guard bloodPressure.contains(typeIdentifier) else { return plainWindows(for: typeIdentifier, in: sources) }
        return bloodPressure.map { plainWindows(for: $0, in: sources) }.reduce(nil) { (both: [String: [HealthKitDirectWindow]]?, one) in
            guard let both else { return one }
            return both.reduce(into: [:]) { result, entry in
                let shared = entry.value.flatMap { window in (one[entry.key] ?? []).map(window.intersection) }.filter { !$0.isEmpty }
                if !shared.isEmpty { result[entry.key] = shared.sorted { $0.since < $1.since } }
            }
        } ?? [:]
    }

    private static func plainWindows(
        for typeIdentifier: String,
        in sources: [HealthKitDirectSource]
    ) -> [String: [HealthKitDirectWindow]] {
        var windows: [String: [HealthKitDirectWindow]] = [:]
        for source in sources where source.types.contains(typeIdentifier) {
            let window = HealthKitDirectWindow(since: source.since, until: source.until)
            guard let key = key(source.bundleID), !window.isEmpty else { continue }
            windows[key, default: []].append(window)
        }
        return windows.mapValues { $0.sorted { $0.since < $1.since } }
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
    /// The server does not have the feature (any more): it says nothing about
    /// its connections, so what they brought has to be assumed
    /// (``HealthKitDirectSourceState/handoverMargin``).
    var isUnsupported = false

    public init(sources: [HealthKitDirectSource]) {
        self.sources = sources
    }

    static var unsupported: Self {
        var list = Self(sources: [])
        list.isUnsupported = true
        return list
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

    struct Piece: Equatable {
        let start: Date
        let end: Date?
        /// The end belongs to the stretch that begins there.
        var endIsOpen = false
    }

    /// What is left of this stretch where none of `others` lies.
    func without(_ others: [HealthKitDirectWindow]) -> [Piece] {
        var pieces: [Piece] = []
        var start = since
        // Behind a stretch taken out, its last instant is covered.
        var startIsCovered = false
        for other in others.sorted(by: { $0.since < $1.since }) {
            if let until, other.since > until { break }
            if let end = other.until, end < start { continue }
            if other.since > start { pieces.append(Piece(start: start, end: other.since, endIsOpen: true)) }
            guard let end = other.until else { return pieces }
            start = end
            startIsCovered = true
        }
        if until.map({ start < $0 || (start == $0 && !startIsCovered) }) ?? true { pieces.append(Piece(start: start, end: until)) }
        return pieces
    }
}

/// What the phone left out of one HealthKit type, and what it still owes.
///
/// Kept beside the type's cursor, one record per account. The rule: a reading
/// that was left out and that no stretch of the list covers any more is owed,
/// and stays owed until the server has it. So a change of the list never drops
/// anything, it only turns left-out spans into ``gaps``.
struct HealthKitDirectSourceState: Codable, Sendable, Equatable {
    static let formatVersion = 2
    /// How far before the last answer that still listed an app its readings are
    /// sent when the server loses the whole feature. It listed the app only
    /// while the connection delivered, so what is older arrived. A week, like
    /// `HealthSampleSplitPolicy.replayMargin`. With the feature an entry only
    /// goes when everything was deleted, and then all of it is sent.
    static let handoverMargin: TimeInterval = 7 * 86400
    /// A reading belongs to a stretch by its end, and Apple Health is searched
    /// by the start. No sample is longer than four days, so a walk begins this
    /// much earlier; what is covered by a stretch is left out again on the way.
    static let longestSample: TimeInterval = 4 * 86400

    struct Rule: Codable, Sendable, Equatable {
        /// Oldest first.
        var windows: [HealthKitDirectWindow]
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

    /// By the end of the reading: a night that ends after the connection did
    /// was not brought.
    func leavesOut(app: String?, end: Date) -> Bool {
        guard let app else { return false }
        return rules[app]?.windows.contains { $0.contains(end) } ?? false
    }

    /// Remembers that a reading was left out. Before the cursor passes it.
    mutating func noteLeftOut(app: String, start: Date) {
        guard var rule = rules[app] else { return }
        rule.earliestSkipped = min(rule.earliestSkipped ?? start, start)
        rules[app] = rule
    }

    /// Takes the server's current stretches for this type. `isUnsupported`:
    /// the server says nothing about connections at all. `mayStillList` names
    /// the apps whose absence from `windows` proves nothing.
    mutating func apply(
        _ windows: [String: [HealthKitDirectWindow]],
        at now: Date,
        isUnsupported: Bool = false,
        mayStillList: (String) -> Bool = { _ in false }
    ) {
        let windows = windows.mapValues(sinceReset).filter { !$0.value.isEmpty }
        for (app, rule) in rules.sorted(by: { $0.key < $1.key }) {
            let current = windows[app] ?? []
            if current.isEmpty, mayStillList(app) { continue }
            if current != rule.windows, let earliest = rule.earliestSkipped {
                if isUnsupported {
                    oweSinceLastSeen(app, rule: rule, earliest: earliest, at: now)
                } else {
                    for piece in rule.windows.flatMap({ $0.without(current) }) {
                        owe(app, from: max(earliest, piece.start - Self.longestSample), end: piece.end, inclusive: !piece.endIsOpen)
                    }
                }
            }
            rules[app] = current.isEmpty ? nil : Rule(
                windows: current,
                earliestSkipped: rule.earliestSkipped.flatMap { Self.earliest(from: $0, in: current) },
                seenAt: now
            )
        }
        for (app, current) in windows where rules[app] == nil {
            rules[app] = Rule(windows: current, seenAt: now)
        }
    }

    /// Without any word from the server: a stretch that had ended was brought
    /// up to its end, a running one up to shortly before it was last listed.
    private mutating func oweSinceLastSeen(_ app: String, rule: Rule, earliest: Date, at now: Date) {
        let start = max(earliest, min(rule.seenAt, now) - Self.handoverMargin)
        for window in rule.windows where window.until.map({ $0 > rule.seenAt }) ?? true {
            owe(app, from: start, end: window.until, inclusive: true)
        }
    }

    /// The start of the oldest reading that may still be left out under
    /// `windows`, given that none before `skipped` was.
    private static func earliest(from skipped: Date, in windows: [HealthKitDirectWindow]) -> Date? {
        windows.filter { $0.until.map { skipped <= $0 } ?? true }.map { max(skipped, $0.since - longestSample) }.min()
    }

    /// The record after "Daten zurücksetzen": the type is read again from the
    /// start, so nothing is owed, and a connection counts from here on.
    func afterReset(at now: Date) -> Self {
        var next = Self(resetAt: now)
        next.rules = rules.mapValues { Rule(windows: next.sinceReset($0.windows), seenAt: $0.seenAt) }
            .filter { !$0.value.windows.isEmpty }
        return next
    }

    private func sinceReset(_ windows: [HealthKitDirectWindow]) -> [HealthKitDirectWindow] {
        guard let resetAt else { return windows }
        return windows.map { HealthKitDirectWindow(since: max($0.since, resetAt), until: $0.until) }.filter { !$0.isEmpty }
    }

    private mutating func owe(_ app: String, from start: Date, end: Date?, inclusive: Bool) {
        if let end, end < start || (end == start && !inclusive) { return }
        let gap = Gap(app: app, start: start, end: end, endInclusive: inclusive)
        if !gaps.contains(gap) { gaps.append(gap) }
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
