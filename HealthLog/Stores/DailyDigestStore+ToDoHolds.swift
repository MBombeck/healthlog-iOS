import Foundation

/// "Später" on a row of "To do today" (Alex, 28 Nov 2026): the row leaves
/// until a moment the screen chose (an hour for a dose, the next day for the
/// rest) and comes back on its own. Kept on the device only: the server's
/// rows stay as they are, the app only does not show them for a while.
public extension DailyDigestStore {
    /// Puts a row off until `until`. Holds that have run out are dropped on
    /// the way.
    func snoozeToDo(key: String, until: Date) {
        var holds = toDoHolds.filter { $0.value > now() }
        holds[key] = until
        setToDoHolds(holds)
    }

    /// The holds that still run.
    func activeToDoHolds() -> [String: Date] {
        let current = now()
        return toDoHolds.filter { $0.value > current }
    }

    internal nonisolated static func readHolds(_ defaults: UserDefaults) -> [String: Date] {
        guard let stored = defaults.dictionary(forKey: toDoHoldsKey) as? [String: Double] else { return [:] }
        return stored.mapValues { Date(timeIntervalSince1970: $0) }
    }
}
