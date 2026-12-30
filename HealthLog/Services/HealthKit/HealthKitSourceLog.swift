import Foundation
import Synchronization

/// When each app last wrote to Apple Health, so one that went quiet can be
/// named (#298). Same rule as the Android app (`RunLog.kt`).
///
/// Names and days only, no reading. Local, one record per account.
struct HealthKitSourceLog: Codable, Equatable, Sendable {
    struct Source: Codable, Equatable, Sendable {
        var name: String
        var newest: Date
        /// Starts of the local days it wrote on, the last ``keptDays``.
        var days: [Date] = []
    }

    /// Bundle id to what was seen of it.
    var sources: [String: Source] = [:]

    /// Days per app the regularity check looks back over.
    static let keptDays = 14
    /// Quiet this long, after writing regularly, an app is named.
    static let quietAfter: TimeInterval = 48 * 3600
    /// Days of the week up to its newest reading an app must have written on.
    static let regularDays = 4
    /// An app silent for longer was put away on purpose; it leaves the list.
    static let forgottenAfter: TimeInterval = 60 * 86400

    /// Takes one sighting. A time ahead of now (an app's clock) counts as now.
    mutating func note(bundleID: String, name: String, dates: [Date], now: Date, calendar: Calendar) {
        let seen = dates.map { min($0, now) }
        guard let latest = seen.max() else { return }
        let prior = sources[bundleID]
        let newest = max(latest, prior?.newest ?? .distantPast)
        let days = Set(seen.map { calendar.startOfDay(for: $0) }).union(prior?.days ?? [])
        let floor = Self.day(-(Self.keptDays - 1), from: newest, calendar)
        sources[bundleID] = Source(name: name, newest: newest, days: days.filter { $0 >= floor }.sorted())
    }

    /// Every app still in use, the one that wrote last first.
    func current(now: Date) -> [Source] {
        sources.values
            .filter { now.timeIntervalSince($0.newest) < Self.forgottenAfter }
            .sorted { ($0.newest, $1.name) > ($1.newest, $0.name) }
    }

    /// Apps that wrote regularly and then stopped, longest quiet first.
    func quiet(now: Date, calendar: Calendar) -> [Source] {
        current(now: now).reversed().filter { source in
            let week = Self.day(-6, from: source.newest, calendar)
            return now.timeIntervalSince(source.newest) >= Self.quietAfter
                && source.days.count(where: { $0 >= week }) >= Self.regularDays
        }
    }

    private static func day(_ offset: Int, from date: Date, _ calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: offset, to: start) ?? start
    }
}

enum HealthKitSourceLogStore {
    static let keyPrefix = "hl.healthkit.sourceLog."

    private static let lock = Mutex(())

    static func key(ownerID: String?) -> String {
        keyPrefix + HealthKitBackfillWindowStore.partitionToken(for: ownerID)
    }

    static func load(ownerID: String?, defaults: UserDefaults = .standard) -> HealthKitSourceLog {
        lock.withLock { _ in read(ownerID: ownerID, defaults: defaults) }
    }

    static func update(
        ownerID: String?,
        defaults: UserDefaults = .standard,
        _ change: (inout HealthKitSourceLog) -> Void
    ) {
        lock.withLock { _ in
            let before = read(ownerID: ownerID, defaults: defaults)
            var log = before
            change(&log)
            guard log != before, let data = try? JSONEncoder().encode(log) else { return }
            defaults.set(data, forKey: key(ownerID: ownerID))
        }
    }

    static func clear(for ownerID: String?, defaults: UserDefaults = .standard) {
        lock.withLock { _ in defaults.removeObject(forKey: key(ownerID: ownerID)) }
    }

    private static func read(ownerID: String?, defaults: UserDefaults) -> HealthKitSourceLog {
        defaults.data(forKey: key(ownerID: ownerID))
            .flatMap { try? JSONDecoder().decode(HealthKitSourceLog.self, from: $0) } ?? HealthKitSourceLog()
    }
}

#if canImport(HealthKit)
    import HealthKit

    extension HealthKitSourceLogStore {
        /// Notes who wrote one collected page. This app's own copies do not
        /// count: they say nothing about another app.
        static func note(
            _ samples: [HKSample],
            ownerID: String,
            now: Date = Date(),
            defaults: UserDefaults = .standard
        ) {
            let own = HKSource.default()
            let bySource = Dictionary(grouping: samples, by: \.sourceRevision.source).filter { $0.key != own }
            guard !bySource.isEmpty else { return }
            update(ownerID: ownerID, defaults: defaults) { log in
                for (source, written) in bySource {
                    log.note(
                        bundleID: source.bundleIdentifier,
                        name: source.name,
                        dates: written.map(\.endDate),
                        now: now,
                        calendar: .current
                    )
                }
            }
        }
    }
#endif
