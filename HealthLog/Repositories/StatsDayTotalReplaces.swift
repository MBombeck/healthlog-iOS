import Foundation

/// `replaces` on the `stats:<type>:<yyyy-MM-dd>` day totals of
/// `POST /api/measurements/batch` (server 1.51.0). Hourly sums, pulse windows
/// and single readings never carry it.
///
/// Sent only while `GET /api/version` lists ``capability``; without the key the
/// last write wins, as before. With it every day total carries the field, the
/// rising ones too.
enum StatsDayTotalReplaces {
    static let capability = "measurements.stats-replaces"

    static func isSent(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.hasCapability(capability, defaults: defaults)
    }

    /// The type and the day of a day total's id, `nil` for every other row.
    static func identity(of externalId: String) -> (series: String, day: String)? {
        let parts = externalId.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "stats", !parts[1].isEmpty else { return nil }
        let day = parts[2].split(separator: "-", omittingEmptySubsequences: false)
        guard day.map(\.count) == [4, 2, 2], day.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return nil }
        return (String(parts[1]), String(parts[2]))
    }

    /// `entry` with the totals this device sent for the day.
    static func stamp(
        _ entry: HealthKitBatchEntryDTO,
        ledger: DayTotalLedger,
        ownerID: String,
        defaults: UserDefaults = .standard
    ) -> HealthKitBatchEntryDTO {
        guard isSent(defaults: defaults), let id = identity(of: entry.externalId) else { return entry.withReplaces(nil) }
        return entry.withReplaces(
            ledger.replaces(.measurements, series: id.series, day: id.day, unit: entry.unit, ownerID: ownerID)
        )
    }

    /// For a row that was kept and goes out later (outbox, skip register). Its
    /// total is older than what the ledger knows, so it claims nothing: it may
    /// fill a day or raise it, never lower it.
    static func withoutClaim(_ entry: HealthKitBatchEntryDTO, defaults: UserDefaults = .standard) -> HealthKitBatchEntryDTO {
        entry.withReplaces(isSent(defaults: defaults) && identity(of: entry.externalId) != nil ? .unknown : nil)
    }

    /// Before the request (``DayTotalLedger/open(_:family:ownerID:now:)``).
    static func open(_ entries: [HealthKitBatchEntryDTO], ledger: DayTotalLedger, ownerID: String, now: Date) {
        ledger.open(entries.compactMap(total), family: .measurements, ownerID: ownerID, now: now)
    }

    /// Remembers the day totals the server stored. A row answered with a reason
    /// is not stored as it was sent, and `lower_than_stored` and `stale` say
    /// that another total stands there.
    static func remember(_ outcomes: [BatchUploadOutcome], ledger: DayTotalLedger, ownerID: String, now: Date) {
        let answered = { (isWanted: (HealthKitBatchRowVerdict) -> Bool) in
            outcomes.flatMap { outcome in
                outcome.rowVerdicts.filter(isWanted).compactMap { total(outcome.chunk[$0.index]) }
            }
        }
        ledger.remember(answered { $0.isStored && $0.reason == nil }, family: .measurements, ownerID: ownerID, now: now)
        ledger.withdraw(
            answered { $0.reason.map(MeasurementBatchAcceptance.anotherTotalStands.contains) ?? false },
            family: .measurements, ownerID: ownerID, now: now
        )
    }

    /// The days, by type, whose total above 0 got no answer. Empty while the
    /// server does not know the rule.
    static func unansweredDays(ledger: DayTotalLedger, ownerID: String, defaults: UserDefaults) -> [String: Set<String>] {
        guard isSent(defaults: defaults) else { return [:] }
        var days: [String: Set<String>] = [:]
        for (key, sum) in ledger.sums(.measurements, ownerID: ownerID) where sum.open.contains(where: { $0 > 0 }) {
            let parts = key.split(separator: "|").map(String.init)
            if parts.count == 2 { days[parts[0], default: []].insert(parts[1]) }
        }
        return days
    }

    private static func total(_ entry: HealthKitBatchEntryDTO) -> DayTotalLedger.Total? {
        identity(of: entry.externalId).map { .init(series: $0.series, day: $0.day, amount: entry.value, unit: entry.unit) }
    }
}

/// The same for the hours of a day (`stats:<type>:<yyyy-MM-dd>T<HH>`), which the
/// server keeps as one number per local hour. Nothing lists ``capability`` yet.
///
/// The hour that comes twice in autumn is one number too, the sum of both rows
/// under its id, so what is remembered and named is the sum.
enum StatsHourReplaces {
    static let capability = "measurements.hour-replaces"

    static func isSent(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.hasCapability(capability, defaults: defaults)
    }

    private static func total(_ externalId: String, amount: Double, unit: String) -> DayTotalLedger.Total? {
        let parts = externalId.split(separator: ":").map(String.init)
        guard parts.count == 3 else { return nil }
        return .init(series: parts[1], day: parts[2], amount: amount, unit: unit)
    }

    private static func totals(_ entries: [HealthKitBatchEntryDTO]) -> [DayTotalLedger.Total] {
        Dictionary(grouping: entries, by: \.externalId).compactMap { id, rows in
            total(id, amount: rows.map(\.value).reduce(0, +), unit: rows[0].unit)
        }
    }

    static func stamp(
        _ entries: [HealthKitBatchEntryDTO],
        ledger: DayTotalLedger,
        ownerID: String,
        defaults: UserDefaults
    ) -> [HealthKitBatchEntryDTO] {
        guard isSent(defaults: defaults) else { return entries }
        return entries.map { entry in
            guard let hour = total(entry.externalId, amount: entry.value, unit: entry.unit) else { return entry }
            return entry.withReplaces(ledger.replaces(.hours, series: hour.series, day: hour.day, unit: hour.unit, ownerID: ownerID))
        }
    }

    static func open(_ entries: [HealthKitBatchEntryDTO], ledger: DayTotalLedger, ownerID: String, now: Date) {
        ledger.open(totals(entries), family: .hours, ownerID: ownerID, now: now)
    }

    static func remember(_ outcomes: [BatchUploadOutcome], ledger: DayTotalLedger, ownerID: String, now: Date) {
        for outcome in outcomes {
            let ids = { (isWanted: (HealthKitBatchRowVerdict) -> Bool) in
                Set(outcome.rowVerdicts.filter(isWanted).map { outcome.chunk[$0.index].externalId })
            }
            let hours = { (ids: Set<String>) in totals(outcome.chunk.filter { ids.contains($0.externalId) }) }
            // An hour in two rows is stored when both are. One without an answer
            // stays open.
            let answered = Set(outcome.rowVerdicts.map(\.index))
            let unstored = ids { !$0.isStored || $0.reason != nil }
                .union(outcome.chunk.indices.filter { !answered.contains($0) }.map { outcome.chunk[$0].externalId })
            ledger.remember(hours(ids { $0.isStored }.subtracting(unstored)), family: .hours, ownerID: ownerID, now: now)
            ledger.withdraw(
                hours(ids { $0.reason.map(MeasurementBatchAcceptance.anotherTotalStands.contains) ?? false }),
                family: .hours, ownerID: ownerID, now: now
            )
        }
    }

    /// The hours this device sent with a value above 0, by external id.
    static func sentWithValue(ledger: DayTotalLedger, ownerID: String) -> Set<String> {
        Set(ledger.sums(.hours, ownerID: ownerID).filter { $0.value.known.contains { $0 > 0 } }.keys.map {
            "stats:" + $0.replacingOccurrences(of: "|", with: ":")
        })
    }
}

extension HealthKitBatchPayload {
    /// A kept page as it may go out now (``StatsDayTotalReplaces/withoutClaim(_:defaults:)``).
    func withoutDayTotalClaims() -> HealthKitBatchPayload {
        HealthKitBatchPayload(entries: entries.map { StatsDayTotalReplaces.withoutClaim($0) }, syncTrigger: syncTrigger)
    }
}
