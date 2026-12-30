import Foundation

/// The nutrient day totals this device sent, read from the ``DayTotalLedger``.
///
/// The nutrient read skips days without samples, so a day whose last protein
/// sample was deleted in Apple Health would keep its old total on the server.
/// The correction is a re-post of `0`: a day the ledger remembers with an
/// amount, read again inside the window and now without any, goes out as `0`,
/// for every synced code (N4, 1.7). Server 1.51.0 takes it only together with
/// the total it `replaces`.
///
/// Builds up to 1.7 kept the days, without their totals, in the defaults. That
/// list travelled in a backup, so a phone set up from one took the days Apple
/// Health had not filled yet for emptied ones. It is not carried over
/// (``dropOldList(partition:defaults:)``): the first sweep after the update
/// remembers what it sends, and a deletion before that sweep is not corrected.
struct NutrientDayTotals {
    /// `replaces` per entry (server 1.51.0).
    enum Replaces {
        static let capability = "nutrients.replaces"
    }

    /// `computedAt` per entry (server 1.51.0).
    enum ComputedAt {
        static let capability = "nutrients.computed-at"
    }

    static let oldListPrefix = "hl.nutrients.macroDays."

    let defaults: UserDefaults
    let ledger: DayTotalLedger
    let ownerID: String?

    static func dropOldList(partition: String, defaults: UserDefaults) {
        defaults.removeObject(forKey: oldListPrefix + partition)
    }

    private var sendsReplaces: Bool {
        KnownServerVersion.hasCapability(Replaces.capability, defaults: defaults)
    }

    /// `code|yyyy-MM-dd` of every day sent with an amount. One without an answer
    /// counts only where the server checks what a `0` replaces.
    var postedDays: Set<String> {
        let open = sendsReplaces
        return Set(ledger.sums(.nutrients, ownerID: ownerID).filter { _, sum in
            (open ? sum.known : sum.amount.map { [$0] } ?? []).contains { $0 > 0 }
        }.keys)
    }

    /// After a data reset no day stands at the server any more.
    func forget() {
        ledger.forget(ownerID: ownerID, families: [.nutrients])
    }

    /// `entries` as they go out: when they were summed, and what this device
    /// sent for each day. Either field only where the server lists it.
    func stamped(_ entries: [NutrientIntakeEntryDTO], computedAt: Date) -> [NutrientIntakeEntryDTO] {
        let sendsReplaces = sendsReplaces
        let sendsComputedAt = KnownServerVersion.hasCapability(ComputedAt.capability, defaults: defaults)
        guard sendsReplaces || sendsComputedAt else { return entries }
        return entries.map { entry in
            var entry = entry
            if sendsComputedAt { entry.computedAt = computedAt }
            if sendsReplaces {
                entry.replaces = ledger.replaces(
                    .nutrients, series: entry.nutrient.rawValue, day: entry.day, unit: entry.unit, ownerID: ownerID
                )
            }
            return entry
        }
    }

    /// Before the request (``DayTotalLedger/open(_:family:ownerID:now:)``).
    func open(_ entries: [NutrientIntakeEntryDTO], now: Date) {
        ledger.open(entries.map(Self.total), family: .nutrients, ownerID: ownerID, now: now)
    }

    /// After one answer: remembers the totals the server stored, as sent. A
    /// skipped one is not, and is withdrawn where another total stands.
    func remember(_ posted: [NutrientIntakeEntryDTO], answer: NutrientBatchResponseDTO, now: Date) {
        let skipped = Set(answer.skipped.map(\.index))
        let stored = answer.entries
            .filter { ($0.status == .inserted || $0.status == .updated) && !skipped.contains($0.index) }
            .map(\.index)
        let refused = answer.skipped.filter { MeasurementBatchAcceptance.anotherTotalStands.contains($0.reason) }.map(\.index)
        let totals = { (indexes: [Int]) in indexes.filter(posted.indices.contains).map { Self.total(posted[$0]) } }
        ledger.remember(totals(stored), family: .nutrients, ownerID: ownerID, now: now)
        ledger.withdraw(totals(refused), family: .nutrients, ownerID: ownerID, now: now)
    }

    private static func total(_ entry: NutrientIntakeEntryDTO) -> DayTotalLedger.Total {
        .init(series: entry.nutrient.rawValue, day: entry.day, amount: entry.amount, unit: entry.unit)
    }

    /// `entries` plus a `0` for every remembered day in `[fromDay, toDay]` the
    /// read no longer returned.
    ///
    /// A `0` goes out only for a code that still has samples on another day
    /// of the same window. A code whose whole window reads empty although it
    /// had totals looks exactly like revoked read access: nothing is sent,
    /// and ``unreadableKey`` tells Sync Diagnostics to suggest checking the
    /// permissions (macros).
    ///
    /// H2 (1.7) — `readFromDay` names, per code, the first day the read could
    /// see when a limited Apple Health window moved its start. A remembered
    /// day before it is unknown, not empty, and keeps its total. A code mapped
    /// to `nil` (HealthKit could not say) gets no `0` at all. `macrosOpen`:
    /// whether the server takes macro codes.
    func withZeroCorrections(
        _ entries: [NutrientIntakeEntryDTO],
        fromDay: String,
        toDay: String,
        readFromDay: [String: String?] = [:],
        macrosOpen: Bool = true
    ) -> [NutrientIntakeEntryDTO] {
        let present = Set(entries.map { $0.nutrient.rawValue + "|" + $0.day })
        // The read may reach further back than the corrections (a wide sweep);
        // a sample from before says nothing about these days.
        let readCodes = Set(entries.filter { $0.day >= fromDay }.map(\.nutrient.rawValue))
        let macroCodes = Set(NutrientCatalog.macros.map(\.code.rawValue))
        var unreadable = false
        let units = Self.units(macrosOpen: macrosOpen)
        var corrected = entries
        for posted in postedDays.sorted() where !present.contains(posted) {
            let parts = posted.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[1] >= fromDay, parts[1] <= toDay, let item = units[parts[0]] else { continue }
            guard readCodes.contains(parts[0]) else {
                if macroCodes.contains(parts[0]) { unreadable = true }
                continue
            }
            if let floor = readFromDay[parts[0]] {
                guard let floor, parts[1] >= floor else { continue }
            }
            corrected.append(NutrientIntakeEntryDTO(day: parts[1], nutrient: item.0, unit: item.1, amount: 0))
        }
        defaults.set(unreadable, forKey: Self.unreadableKey)
        return corrected
    }

    private static func units(macrosOpen: Bool) -> [String: (NutrientCode, String)] {
        let items = NutrientCatalog.syncItems(includingMacros: macrosOpen)
        return Dictionary(items.map { ($0.code.rawValue, ($0.code, $0.unit)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Set when the last sweep found macro totals it could no longer read.
    static let unreadableKey = "hl.nutrients.macroUnreadable"

    static func isUnreadable(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: unreadableKey)
    }

    /// ``withZeroCorrections(_:fromDay:toDay:readFromDay:macrosOpen:)`` over a
    /// sweep window. Macro codes only while the server takes them (contract
    /// §5). `readFrom`: per code, the instant before which the read could not
    /// see (`nil` value: HealthKit could not say).
    func correcting(
        _ entries: [NutrientIntakeEntryDTO],
        from: Date,
        to now: Date,
        calendar: Calendar,
        readFrom: [String: Date?] = [:]
    ) -> [NutrientIntakeEntryDTO] {
        let macrosOpen = AppleHealthIngestCapability.isAvailable(.nutrientMacros, defaults: defaults)
        let fromDay = Self.dayKey(from, calendar: calendar)
        let readFromDay = readFrom.mapValues { floor in floor.map { Self.dayKey($0, calendar: calendar) } }
        return withZeroCorrections(
            entries,
            fromDay: fromDay,
            toDay: Self.dayKey(now, calendar: calendar),
            readFromDay: readFromDay,
            macrosOpen: macrosOpen
        )
    }

    /// `yyyy-MM-dd` in `calendar`, the day key the nutrient reads use.
    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        CalendarDate.key(forPicked: date, calendar: calendar)
    }
}
