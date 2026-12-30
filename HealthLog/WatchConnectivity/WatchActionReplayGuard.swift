import Foundation

/// Build 273 (sync audit B3) — `WCSession.transferUserInfo` is at-least-once.
/// A watch action that is delivered twice (reconnect after a phone kill, a
/// retried transfer) must be handled once: the phone remembers the outcome it
/// produced per action id and answers a redelivery with that outcome instead
/// of recording a second intake / mood entry.
///
/// Bounded and persisted in `UserDefaults` (no health data: an opaque id and
/// a three-valued outcome), oldest ids evicted first.
public final class WatchActionReplayGuard: @unchecked Sendable {
    public static let capacity = 64
    private static let key = "hl.watch.actionOutcomes.v1"

    private let defaults: UserDefaults
    private let lock = NSLock()
    /// Insertion-ordered `[id, outcomeRaw]` pairs.
    private var entries: [[String]]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = (defaults.array(forKey: Self.key) as? [[String]]) ?? []
    }

    /// The outcome already produced for `id`, or `nil` when the action is new.
    public func priorOutcome(for id: String) -> WatchAckOutcome? {
        lock.lock()
        defer { lock.unlock() }
        guard let pair = entries.last(where: { $0.first == id }), pair.count == 2 else { return nil }
        return WatchAckOutcome(rawValue: pair[1])
    }

    /// Record the outcome for `id`, evicting the oldest entries past capacity.
    public func remember(_ id: String, outcome: WatchAckOutcome) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.first == id }
        entries.append([id, outcome.rawValue])
        if entries.count > Self.capacity {
            entries.removeFirst(entries.count - Self.capacity)
        }
        defaults.set(entries, forKey: Self.key)
    }
}

/// **#366 — dose actions the phone has received and not answered yet.**
/// `transferUserInfo` delivers an action once. A process the system ends while
/// today's list is read, or while an earlier action is written, would take the
/// tap with it; the next one handles what is still here. Taking up a dose
/// twice is harmless: it is written by its slot, which holds one take.
final class WatchActionInbox: Sendable {
    private static let key = "hl.watch.doseActions.v1"
    /// A skip or "later" is dropped after this long: the day it was for is
    /// over. The wrist is told (``removeExpired(now:)``). A take is never too
    /// old (#386): it is written late, at the time it was tapped, or the
    /// wrist is told why not.
    static let maxAge: TimeInterval = 24 * 60 * 60

    private let suiteName: String?
    private let lock = NSLock()

    init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    func pending(now: Date = .now) -> [WatchAction] {
        lock.withLock { stored().filter { !Self.isExpired($0, at: now) } }
    }

    /// Takes out what is too old to be written, so that somebody can say so.
    func removeExpired(now: Date = .now) -> [WatchAction] {
        var expired: [WatchAction] = []
        change { actions in
            expired = actions.filter { Self.isExpired($0, at: now) }
            actions.removeAll { Self.isExpired($0, at: now) }
        }
        return expired
    }

    private static func isExpired(_ action: WatchAction, at now: Date) -> Bool {
        if case .markIntake(_, .taken, _) = action.kind { return false }
        return now.timeIntervalSince(action.tappedAt) > maxAge
    }

    func add(_ action: WatchAction) {
        change { $0 = $0.filter { $0.id != action.id } + [action] }
    }

    func remove(_ id: String) {
        change { $0.removeAll { $0.id == id } }
    }

    func clear() {
        change { $0 = [] }
    }

    private func change(_ body: (inout [WatchAction]) -> Void) {
        lock.withLock {
            var actions = stored()
            body(&actions)
            if actions.isEmpty {
                defaults.removeObject(forKey: Self.key)
            } else {
                defaults.set(try? JSONEncoder().encode(actions), forKey: Self.key)
            }
        }
    }

    private func stored() -> [WatchAction] {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([WatchAction].self, from: $0) } ?? []
    }
}
