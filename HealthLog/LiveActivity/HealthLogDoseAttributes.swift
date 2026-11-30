import Foundation
#if canImport(ActivityKit)
    import ActivityKit
#endif

// **#190 (17:58 to 18:29) — the Live Activity the relay starts.**
//
// The relay starts and updates only Activities of this type (`relayStart`).
// Its attributes are `{"v":1}` and its content state is the relay's closed
// template: no name, no dose, no medication id. The app learns the started
// dose from its own server (`push.device.liveActivityStarted`) and writes the
// name into the App Group, where the widget reads it; until then the Activity
// shows a neutral title. Activities the app starts itself stay
// ``MedicationActivityAttributes``.

/// The relay's six fields. `countdownTarget` is unix seconds, `0` for none,
/// unlike ActivityKit's default date encoding; an unknown status reads as
/// neutral.
public struct HealthLogDoseContentState: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Hashable, Sendable {
        case pending
        case due
        case overdue
        case snoozed
        case taken
        case skipped
        case unknown
    }

    public var status: Status
    /// Unix seconds; `0` means no countdown.
    public var countdownTarget: Int64
    public var isOverdue: Bool
    public var confirmed: Bool
    public var pendingConfirm: Bool
    /// `AUTO`, `H12` or `H24`.
    public var timeFormatRaw: String

    public init(
        status: Status,
        countdownTarget: Int64,
        isOverdue: Bool = false,
        confirmed: Bool = false,
        pendingConfirm: Bool = false,
        timeFormatRaw: String = "AUTO"
    ) {
        self.status = status
        self.countdownTarget = countdownTarget
        self.isOverdue = isOverdue
        self.confirmed = confirmed
        self.pendingConfirm = pendingConfirm
        self.timeFormatRaw = timeFormatRaw
    }

    private enum CodingKeys: String, CodingKey {
        case status, countdownTarget, isOverdue, confirmed, pendingConfirm, timeFormatRaw
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            guard let decoded = try? c.decodeIfPresent(type, forKey: key) else { return nil }
            return decoded
        }
        status = value(String.self, .status).flatMap(Status.init(rawValue:)) ?? .unknown
        countdownTarget = value(Double.self, .countdownTarget).map(Self.countdownSeconds) ?? 0
        isOverdue = value(Bool.self, .isOverdue) ?? false
        confirmed = value(Bool.self, .confirmed) ?? false
        pendingConfirm = value(Bool.self, .pendingConfirm) ?? false
        let format = value(String.self, .timeFormatRaw) ?? "AUTO"
        timeFormatRaw = ["AUTO", "H12", "H24"].contains(format) ? format : "AUTO"
    }

    /// The latest countdown the device accepts (2100-01-01).
    static let maxCountdownSeconds: Int64 = 4_102_444_800

    /// **D1 (10).** Unix seconds from the plaintext content state, or `0`:
    /// a value that is not finite, negative or past ``maxCountdownSeconds``
    /// (`1e300` would trap a plain `Int64(_:)`) is no countdown.
    static func countdownSeconds(_ raw: Double) -> Int64 {
        guard raw.isFinite, raw >= 0, raw <= Double(maxCountdownSeconds) else { return 0 }
        return Int64(raw.rounded(.down))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status == .unknown ? "pending" : status.rawValue, forKey: .status)
        try c.encode(countdownTarget, forKey: .countdownTarget)
        try c.encode(isOverdue, forKey: .isOverdue)
        try c.encode(confirmed, forKey: .confirmed)
        try c.encode(pendingConfirm, forKey: .pendingConfirm)
        try c.encode(timeFormatRaw, forKey: .timeFormatRaw)
    }

    /// The countdown's date, `nil` without one.
    public var countdownDate: Date? {
        countdownTarget > 0 ? Date(timeIntervalSince1970: TimeInterval(countdownTarget)) : nil
    }

    /// Whether the dose is still to be taken.
    public var isOpen: Bool {
        [.pending, .due, .overdue, .snoozed].contains(status) && !confirmed
    }
}

#if canImport(ActivityKit)
    /// `{"v":1}`, from relay 1.50 on `{"v":1,"s":"las-…"}`: nothing about
    /// the dose. `s` is the start id (#196), opaque and random; the dose it
    /// names comes only from the own server (`push.device.liveActivityStarts`).
    /// Optional, so an Activity started by an older relay still decodes.
    public struct HealthLogDoseAttributes: ActivityAttributes {
        public typealias ContentState = HealthLogDoseContentState
        public var v: Int
        public var s: String?

        public init(v: Int = 1, s: String? = nil) {
            self.v = v
            self.s = s
        }
    }
#endif

/// **#196 — the start id of a relay-started Activity.** Opaque ASCII, at most
/// 64 characters; never parsed, compared byte for byte.
public enum RelayStartId {
    public static let maxLength = 64

    /// `raw` when it is a start id this build accepts, else `nil`.
    public static func valid(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.utf8.count <= maxLength,
              raw.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else { return nil }
        return raw
    }

    /// Byte for byte, not by Unicode equivalence.
    public static func same(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return false }
        return Array(lhs.utf8) == Array(rhs.utf8)
    }
}

/// The name of the started dose, as the app resolved it from its own server
/// (`push.device.liveActivityStarted`), shared with the widget through the
/// App Group. Never filled from a push.
public struct RelayLiveActivityLabel: Codable, Sendable, Equatable {
    public let medicationId: String
    public let slotInstant: Date?
    public let title: String
    public let detail: String?
    /// **#196.** The start id the server named this dose for
    /// (`liveActivityStarts[].startId`), `nil` for a dose bound the old way.
    /// Absent from the files of earlier builds, which still decode.
    public let startId: String?

    public static let filename = "relay-live-activity-label.json"

    public init(medicationId: String, slotInstant: Date?, title: String, detail: String?, startId: String? = nil) {
        self.medicationId = medicationId
        self.slotInstant = slotInstant
        self.title = title
        self.detail = detail
        self.startId = startId
    }

    public static var url: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: WidgetAppGroup.identifier)?
            .appendingPathComponent(filename, isDirectory: false)
    }

    public static func read(url: URL? = url) -> RelayLiveActivityLabel? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RelayLiveActivityLabel.self, from: data)
    }

    /// How far the countdown may sit from the label's slot and still name
    /// the same dose. The relay counts to the due time of the slot.
    public static let slotTolerance: TimeInterval = 90 * 60
    /// A snoozed dose counts to the end of its snooze, up to a day later.
    public static let snoozeReach: TimeInterval = 24 * 60 * 60

    /// **R1 (3), (12).** The label an Activity may show, else `nil` (the
    /// neutral title). Never while names stay off the lock screen, read at
    /// render time; and an open dose only while the countdown points at the
    /// label's slot, so the name of an earlier dose never sits on a later one.
    /// A finished dose (no countdown) keeps the label until the app clears it.
    ///
    /// **#196.** A label the server named by start id belongs to the
    /// Activity whose `s` is that id, and to no other; the countdown is not
    /// consulted.
    public static func shown(
        _ label: RelayLiveActivityLabel?,
        for state: HealthLogDoseContentState,
        startId: String? = nil,
        hideNames: Bool
    ) -> RelayLiveActivityLabel? {
        guard !hideNames, let label, !label.title.isEmpty else { return nil }
        return label.pointsAt(state, startId: startId) ? label : nil
    }

    /// Whether this label names the dose of an Activity with `state` and the
    /// start id `startId`: by id when the label has one, else where the
    /// countdown lies. A finished dose (no countdown) points nowhere else.
    func pointsAt(_ state: HealthLogDoseContentState, startId activityStartId: String? = nil) -> Bool {
        if let startId { return RelayStartId.same(startId, activityStartId) }
        guard state.isOpen, let target = state.countdownDate else { return true }
        guard let slot = slotInstant else { return false }
        let offset = target.timeIntervalSince(slot)
        if abs(offset) <= Self.slotTolerance { return true }
        return state.status == .snoozed && offset > 0 && offset <= Self.snoozeReach
    }

    /// The same dose without its name ("Hide names" is on): the Activity
    /// still knows which dose its button records.
    public var withoutName: RelayLiveActivityLabel {
        RelayLiveActivityLabel(medicationId: medicationId, slotInstant: slotInstant, title: "", detail: nil, startId: startId)
    }

    /// `nil` removes the label.
    public static func write(_ label: RelayLiveActivityLabel?, url: URL? = url) {
        guard let url else { return }
        guard let label else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(label) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        // D4 (10): the label names a medication; it never goes into a backup.
        var excluded = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
    }
}

/// The dose a relay Activity's "Taken" button records.
public struct RelayDoseTake: Sendable, Equatable {
    public let medicationId: String
    /// The server's canonical slot (`liveActivityStarts[].slotInstant`, on
    /// older servers `liveActivityStarted.slotInstant`).
    public let slot: Date
}

/// **One dose per relay Activity (device test 23.11.).**
///
/// The relay's Activities carry nothing about their dose, and 1.7.0 (322)
/// kept one name for all of them: two Activities whose countdowns lay within
/// 90 minutes both wore the name of the dose the server named last, so one
/// dose stood on the Lock Screen twice, and neither could be answered there.
/// Here every Activity has its own entry, keyed by its id (the widget reads
/// `ActivityViewContext.activityID`). An Activity without an entry stays
/// neutral and gets no button.
public enum RelayActivityLabels {
    public static let filename = "relay-live-activity-labels.json"

    public static var url: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: WidgetAppGroup.identifier)?
            .appendingPathComponent(filename, isDirectory: false)
    }

    /// `nil` when the file does not exist: this build never wrote it.
    public static func read(url: URL? = url) -> [String: RelayLiveActivityLabel]? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([String: RelayLiveActivityLabel].self, from: data)
    }

    /// Replaces the entries and removes the single label of 1.7.0 (322): from
    /// the first write on only an Activity's own entry names it.
    public static func write(
        _ labels: [String: RelayLiveActivityLabel],
        url: URL? = url,
        legacyURL: URL? = RelayLiveActivityLabel.url
    ) {
        RelayLiveActivityLabel.write(nil, url: legacyURL)
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(labels) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        // D4 (10): the entries name medications; they never go into a backup.
        var excluded = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
    }

    /// The entry of exactly this Activity.
    public static func bound(to activityID: String, url: URL? = url) -> RelayLiveActivityLabel? {
        read(url: url)?[activityID]
    }

    /// The label an Activity's title may come from: its own entry. An
    /// Activity that ran through the update from 1.7.0 (322) keeps the single
    /// label of that build until the app has written the entries once.
    public static func named(
        _ activityID: String,
        url: URL? = url,
        legacyURL: URL? = RelayLiveActivityLabel.url
    ) -> RelayLiveActivityLabel? {
        guard let labels = read(url: url) else { return RelayLiveActivityLabel.read(url: legacyURL) }
        return labels[activityID]
    }

    /// The dose the button of an Activity records, else `nil` (no button):
    /// only from the Activity's own entry, only with the server's slot, only
    /// while the dose is open and the entry names this Activity (by its start
    /// id, #196, else by the countdown pointing at that slot).
    public static func take(
        _ bound: RelayLiveActivityLabel?,
        for state: HealthLogDoseContentState,
        startId: String? = nil
    ) -> RelayDoseTake? {
        guard state.isOpen, let bound, let slot = bound.slotInstant, bound.pointsAt(state, startId: startId) else { return nil }
        return RelayDoseTake(medicationId: bound.medicationId, slot: slot)
    }

    /// The running Activity whose entry names this dose.
    public static func activityID(
        medicationId: String,
        slot: Date,
        in labels: [String: RelayLiveActivityLabel]
    ) -> String? {
        labels.first { _, label in
            label.medicationId == medicationId
                && label.slotInstant.map { abs($0.timeIntervalSince(slot)) < 1 } == true
        }?.key
    }
}
