import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

/// Eine pro-Tag-Aggregat-Row fuer einen kumulativen HK-Type. Wird vom
/// `HealthKitStatisticsService` aus `HKStatistics` gebaut und vom Caller
/// (im Composition-Root: `HealthKitService` → `MeasurementBatchUploader`)
/// in eine `HealthKitBatchEntryDTO` plus locked-format `externalId` ueber-
/// fuehrt.
///
/// **externalId-Format** (locked v1.4.30 §12,
/// `08-locked-contracts.md`): `stats:<HKQuantityTypeIdentifier>:<YYYY-MM-DD>`.
/// Das Date-Segment ist user-TZ-Kalender-Tag (nicht UTC) — `dayKey` wird
/// vom Service genau in dieser Form vorgerechnet, damit der Konsument
/// keinen eigenen DateFormatter aufbauen muss.
public struct HealthKitDailyStatRow: Sendable, Equatable {
    /// Raw HK-Identifier (`"HKQuantityTypeIdentifierStepCount"` etc.).
    public let hkIdentifier: String
    /// User-TZ-Calendar-Day-Start (00:00 lokal). Wird als `measuredAt`
    /// zum Server geschickt.
    public let dayStart: Date
    /// Lokal-Kalender-Tag im `yyyy-MM-dd`-Format. Trennzeichen im
    /// `externalId` (siehe `externalId`).
    public let dayKey: String
    /// Kumulativ-Summe fuer den Tag, bereits in der Server-Unit (Steps,
    /// kcal, flights, Meter, Minuten).
    public let value: Double
    /// Server-Wire-Unit (`"steps"`, `"kcal"`, `"flights"`, `"m"`,
    /// `"minutes"`). Spiegelt das `unitMap` aus
    /// `src/lib/validations/measurement.ts`.
    public let unit: String
    /// The zone the day was summed in (#191: a `stats:` row carries it
    /// once the server takes `timeZone`). Not part of the row's identity.
    public let timeZoneIdentifier: String?

    public init(
        hkIdentifier: String,
        dayStart: Date,
        dayKey: String,
        value: Double,
        unit: String,
        timeZoneIdentifier: String? = nil
    ) {
        self.hkIdentifier = hkIdentifier
        self.dayStart = dayStart
        self.dayKey = dayKey
        self.value = value
        self.unit = unit
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    /// Equality without the zone, as before it existed: caches and
    /// dedupe compare rows, and the zone says nothing about the value.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hkIdentifier == rhs.hkIdentifier && lhs.dayStart == rhs.dayStart && lhs.dayKey == rhs.dayKey
            && lhs.value == rhs.value && lhs.unit == rhs.unit
    }

    /// Locked externalId. v1.4.30 §12 — `stats:<HKQuantityTypeIdentifier>:<YYYY-MM-DD>`.
    public var externalId: String {
        "stats:\(hkIdentifier):\(dayKey)"
    }
}

/// Konfigurations-Bundle pro kumulativem HK-Type. Bindet einen
/// `HKQuantityTypeIdentifier` an seine Wire-Unit-Strings + die HK-Unit
/// die der Statistics-Query intern braucht.
/// What one read of every cumulative type produced, and how
/// many types could not be read at all. A read with `failedTypes > 0` did not
/// cover its window, so the sweep that made it is not complete.
public struct HealthKitDailyStatsRead: Sendable, Equatable {
    public let rows: [HealthKitDailyStatRow]
    public let failedTypes: Int
    /// H2 (1.7) — per HK identifier, the instant before which this read could
    /// not see: the start of a limited Apple Health window, or `.distantFuture`
    /// when HealthKit could not say. A day before it that the read did not
    /// return is unknown, not empty, and never corrected to `0`. A type without
    /// an entry was read from the requested start.
    public let unreadableBefore: [String: Date]

    public init(rows: [HealthKitDailyStatRow], failedTypes: Int, unreadableBefore: [String: Date] = [:]) {
        self.rows = rows
        self.failedTypes = failedTypes
        self.unreadableBefore = unreadableBefore
    }
}

public struct HealthKitCumulativeTypeConfig: Sendable, Equatable {
    public let identifier: String
    /// Server-wire-unit-string (siehe `06-ios-responsibilities.md` Tabelle +
    /// `src/lib/validations/measurement.ts` `unitMap`).
    public let wireUnit: String

    public init(identifier: String, wireUnit: String) {
        self.identifier = identifier
        self.wireUnit = wireUnit
    }

    /// Canonical 5 cumulative types (locked v1.4.30 §12). Anchor in einem
    /// Set damit ein paralleler Konsument (`HealthKitService.handleNewSamples`)
    /// schnell pruefen kann, ob ein Sample-Type ueber den per-day-Pfad
    /// (stats) statt per-sample-Pfad (batch.externalId = uuid) geht.
    public static let cumulativeIdentifiers: Set<String> = [
        "HKQuantityTypeIdentifierStepCount",
        "HKQuantityTypeIdentifierActiveEnergyBurned",
        "HKQuantityTypeIdentifierFlightsClimbed",
        "HKQuantityTypeIdentifierDistanceWalkingRunning",
        "HKQuantityTypeIdentifierTimeInDaylight",
        // The exercise and stand rings (server v1.44), day
        // totals like daylight; only where the server maps them.
        "HKQuantityTypeIdentifierAppleExerciseTime",
        "HKQuantityTypeIdentifierAppleStandTime",
        // Resting energy (server v1.47.1), a day total like active energy.
        "HKQuantityTypeIdentifierBasalEnergyBurned",
        // Cycling and rowing distance (server 1.49.0), summed per day so the
        // Watch and the iPhone do not count one ride twice.
        "HKQuantityTypeIdentifierDistanceCycling",
        "HKQuantityTypeIdentifierDistanceRowing",
        // Wheelchair pushes and distance (server 1.51.0), day totals like steps.
        HealthKitWheelchairTypes.pushCount,
        HealthKitWheelchairTypes.distanceWheelchair
    ]

    /// Default-Konfig fuer alle 5 locked cumulative types. Wire-Units
    /// muessen 1:1 zum server-side `unitMap` passen — sonst rejected
    /// die Server-Batch-Route die Row mit `unit_mismatch`.
    public static let defaults: [HealthKitCumulativeTypeConfig] = [
        HealthKitCumulativeTypeConfig(identifier: "HKQuantityTypeIdentifierStepCount", wireUnit: "steps"),
        HealthKitCumulativeTypeConfig(identifier: "HKQuantityTypeIdentifierActiveEnergyBurned", wireUnit: "kcal"),
        HealthKitCumulativeTypeConfig(identifier: "HKQuantityTypeIdentifierFlightsClimbed", wireUnit: "flights"),
        HealthKitCumulativeTypeConfig(identifier: "HKQuantityTypeIdentifierDistanceWalkingRunning", wireUnit: "m"),
        HealthKitCumulativeTypeConfig(identifier: "HKQuantityTypeIdentifierTimeInDaylight", wireUnit: "minutes"),
        HealthKitCumulativeTypeConfig(identifier: "HKQuantityTypeIdentifierAppleExerciseTime", wireUnit: "minutes"),
        HealthKitCumulativeTypeConfig(identifier: "HKQuantityTypeIdentifierAppleStandTime", wireUnit: "minutes"),
        HealthKitCumulativeTypeConfig(identifier: HealthKitBasalEnergy.identifier, wireUnit: HealthKitBasalEnergy.wireUnit),
        HealthKitCumulativeTypeConfig(identifier: "HKQuantityTypeIdentifierDistanceCycling", wireUnit: "m"),
        HealthKitCumulativeTypeConfig(identifier: "HKQuantityTypeIdentifierDistanceRowing", wireUnit: "m"),
        HealthKitCumulativeTypeConfig(identifier: HealthKitWheelchairTypes.pushCount, wireUnit: "count"),
        HealthKitCumulativeTypeConfig(identifier: HealthKitWheelchairTypes.distanceWheelchair, wireUnit: "m")
    ]

    /// The configs the configured server stores yet. A server
    /// before v1.44 would answer the ring rows with `unmappable_identifier`.
    static func serverCollectable(
        _ configs: [HealthKitCumulativeTypeConfig] = defaults,
        serverAccepts: (String) -> Bool = { HealthKitServerTypeGate.serverAccepts($0) }
    ) -> [HealthKitCumulativeTypeConfig] {
        configs.filter { serverAccepts($0.identifier) }
    }
}

#if canImport(HealthKit)

    /// Statistics-Query-Wrapper fuer kumulative HK-Types. Sammelt einen
    /// User-TZ-bucketed Daily-Sum (`HKStatisticsCollectionQuery` mit
    /// `intervalComponents: DateComponents(day: 1)` + `options: .cumulativeSum`)
    /// und liefert eine Liste von `HealthKitDailyStatRow`-Eintraegen, die der
    /// Caller in Batch-DTOs verwandelt und ueber den existierenden
    /// `/api/measurements/batch`-Pfad an den Server schickt.
    ///
    /// **Warum kein Direkt-POST aus dem Service?**
    /// - Wir wollen die Cert-Pinning + Idempotency-Key + 429-Backoff-Logik
    ///   des existierenden `APIClient` + `MeasurementBatchUploader` reuse.
    /// - Der Caller (`HealthKitService`-Orchestrator) kennt den User-Auth-Status
    ///   und kann den Run unterdruecken, bevor wir HK-Queries triggern.
    /// - Tests koennen den Service mit einem Stub-`HealthKitStatisticsQuerying`
    ///   isoliert decken.
    public actor HealthKitStatisticsService {
        private let store: HKHealthStore
        private let baseCalendar: Calendar
        private let timeZoneProvider: (@Sendable () -> TimeZone)?
        private let clock: @Sendable () -> Date
        /// ``HealthKitReadPermission``: no statistics query before the
        /// account's Apple Health sheet was answered. `{ true }` for tests.
        let readPermitted: @Sendable () -> Bool

        /// - Parameter timeZoneProvider: **Audit B-7** — the live server-profile
        ///   zone. The composition root points this at the same
        ///   ``ProfileTimeZoneBox`` the medication / dashboard / measurement day
        ///   keys read, so `dayKey` and `measuredAt` land on the day the server
        ///   consolidates them into (`consolidation-tz.ts`). `nil` (tests,
        ///   previews) leaves `calendar` in charge unchanged.
        public init(
            store: HKHealthStore = HKHealthStore(),
            calendar: Calendar = .current,
            timeZoneProvider: (@Sendable () -> TimeZone)? = nil,
            clock: @escaping @Sendable () -> Date = { Date() },
            readPermitted: @escaping @Sendable () -> Bool = { true }
        ) {
            self.store = store
            baseCalendar = calendar
            self.timeZoneProvider = timeZoneProvider
            self.clock = clock
            self.readPermitted = readPermitted
        }

        /// **The one calendar every day boundary in this service is
        /// cut on.** Reads the profile-zone provider on every access, so a
        /// profile emission (or a device that travelled) is honoured without
        /// rebuilding the actor.
        var dayAnchorCalendar: Calendar {
            Self.dayAnchorCalendar(base: baseCalendar, timeZone: timeZoneProvider?())
        }

        /// Pure resolution rule behind ``dayAnchorCalendar``: the
        /// profile zone replaces the base calendar's zone and nothing else; a
        /// `nil` zone returns the base untouched.
        ///
        /// **What this calendar does NOT reach: the DST day.**
        /// `HKStatisticsCollectionQuery` enumerates its `DateComponents(day: 1)`
        /// interval in the DEVICE calendar, not in this one; only the anchor and
        /// the row keying below are ours. On a day where the two zones observe a
        /// DST transition at different instants — a travelling user, device zone
        /// ≠ profile zone — a bucket start can therefore sit an hour off profile
        /// midnight and fall on the neighbouring profile day. `dayKey` formats
        /// each bucket's own start, so two buckets can then key the same day and
        /// the later one wins; the total for that one day is the second bucket's
        /// rather than their sum. Twice a year, on that one day, for a user who
        /// is away from home across the switch — and the alternative is
        /// re-implementing HealthKit's bucketing. Accepted, and named here so
        /// the next reader recognises it as known rather than as a new bug.
        nonisolated static func dayAnchorCalendar(base: Calendar, timeZone: TimeZone?) -> Calendar {
            guard let timeZone else { return base }
            var calendar = base
            calendar.timeZone = timeZone
            return calendar
        }

        /// Collect daily-sum rows fuer einen Type-Konfig zwischen `from` und
        /// `to` (beide inklusive auf Day-Granularitaet — der Statistics-Query
        /// bucket-trimmed selbst). Liefert leeres Array wenn der Type vom
        /// Device nicht unterstuetzt wird (z.B. `TimeInDaylight` auf einem
        /// pre-iOS-17 SDK ohne den Symbol).
        ///
        /// Anchor-Konvention: `from` wird auf den Start des User-TZ-Tages
        /// runter-gerundet, `to` auf den NAECHSTEN Tagesanfang nach `to`
        /// hoch-gerundet — sonst rutscht der letzte heutige Tag aus dem
        /// Statistics-Output. Die Caller verlassen sich darauf, dass
        /// "heute mit aktuellem Tagestotal" eingeschlossen ist.
        public func dailyRows(
            for config: HealthKitCumulativeTypeConfig,
            from: Date,
            to: Date
        ) async throws -> [HealthKitDailyStatRow] {
            try await dailyRowsReadingFloor(for: config, from: from, to: to).rows
        }

        /// ``dailyRows(for:from:to:)`` plus the instant before which the read
        /// could not see (H2, see ``HealthKitDailyStatsRead/unreadableBefore``).
        func dailyRowsReadingFloor(
            for config: HealthKitCumulativeTypeConfig,
            from: Date,
            to: Date
        ) async throws -> (rows: [HealthKitDailyStatRow], unreadableBefore: Date?) {
            guard readPermitted() else { throw HealthKitReadPermission.NotAnswered() }
            guard let quantityType = HKObjectType.quantityType(
                forIdentifier: HKQuantityTypeIdentifier(rawValue: config.identifier)
            ) else {
                // SDK-Mismatch (z.B. TimeInDaylight auf <iOS17) — leer zurueck,
                // der Caller springt zum naechsten Type.
                return ([], .distantFuture)
            }

            let (anchor, floor) = await readableStartAndFloor(startOfDay(for: from), of: quantityType)
            let interval = DateComponents(day: 1)
            let endExclusive = startOfDay(for: nextDay(after: to))
            guard anchor < endExclusive else { return ([], floor) }
            let predicate = HKQuery.predicateForSamples(
                withStart: anchor,
                end: endExclusive,
                options: []
            )

            let unit = hkUnit(for: config.identifier)
            let collection = try await runStatisticsCollection(
                quantityType: quantityType,
                predicate: predicate,
                anchor: anchor,
                interval: interval
            )

            let rows = Self.rows(
                from: collection,
                identifier: config.identifier,
                wireUnit: config.wireUnit,
                hkUnit: unit,
                anchor: anchor,
                endExclusive: endExclusive,
                calendar: dayAnchorCalendar
            )
            return (rows, floor)
        }

        /// Pure-funktionaler Extractor — getrennt vom Actor-isolated Code,
        /// damit der `enumerateStatistics`-Closure-Pfad nicht den Actor-State
        /// touched und Swift 6 nicht ueber "sending non-Sendable rows" meckert.
        nonisolated static func rows(
            from collection: HKStatisticsCollection,
            identifier: String,
            wireUnit: String,
            hkUnit: HKUnit,
            anchor: Date,
            endExclusive: Date,
            calendar: Calendar
        ) -> [HealthKitDailyStatRow] {
            var rows: [HealthKitDailyStatRow] = []
            collection.enumerateStatistics(from: anchor, to: endExclusive) { stats, _ in
                guard let sum = stats.sumQuantity() else { return }
                let value = sum.doubleValue(for: hkUnit)
                // Skip 0-rows — der Server schreibt sie eh in dieselbe Range-Validation
                // wie ein expliziter 0-POST, und ohne sie sparen wir die meiste Bandbreite
                // (idle-Tage haben keine Daten).
                guard value > 0 else { return }
                let row = HealthKitDailyStatRow(
                    hkIdentifier: identifier,
                    dayStart: stats.startDate,
                    dayKey: dayKey(for: stats.startDate, calendar: calendar),
                    value: value,
                    unit: wireUnit,
                    timeZoneIdentifier: calendar.timeZone.identifier
                )
                rows.append(row)
            }
            return rows
        }

        /// Convenience-Wrapper: Daily-Rows fuer alle Default-Configs in einem
        /// Zeitraum. Einzelne Types deren Query throw'ed werden uebersprungen
        /// (per-type-error blockiert nicht die anderen 4) — aber gezaehlt:
        /// #115 / 0.3, ein Fenster, das nicht gelesen wurde, ist nicht erledigt
        /// (z.B. geschuetzte Daten bei gesperrtem Geraet im Hintergrund).
        public func dailyRowsForAllDefaults(
            from: Date,
            to: Date
        ) async -> HealthKitDailyStatsRead {
            let configs = HealthKitCumulativeTypeConfig.serverCollectable()
            // Before the sheet: no query, and no type counts as read.
            guard readPermitted() else { return HealthKitDailyStatsRead(rows: [], failedTypes: configs.count) }
            var rows: [HealthKitDailyStatRow] = []
            var failedTypes = 0
            var unreadableBefore: [String: Date] = [:]
            for config in configs {
                do {
                    let read = try await dailyRowsReadingFloor(for: config, from: from, to: to)
                    rows += read.rows
                    unreadableBefore[config.identifier] = read.unreadableBefore
                } catch {
                    failedTypes += 1
                    HLLog.healthKit.error(
                        "Stats-Query \(config.identifier, privacy: .private) failed: \(error.localizedDescription, privacy: .private)"
                    )
                }
            }
            return HealthKitDailyStatsRead(rows: rows, failedTypes: failedTypes, unreadableBefore: unreadableBefore)
        }

        /// **GH #48 / server v1.28 — nutrient day-totals.** Same day-anchored
        /// cumulative-sum machinery as ``dailyRows(for:from:to:)`` but with an
        /// EXPLICIT wire unit (`mg` | `ug` | `ml`) rather than the 5-type
        /// measurements switch — the caller (``NutrientDailySyncCoordinator``)
        /// resolves the HK mass/volume unit from the catalog. Returns rows carrying
        /// `dayKey` (user-TZ `yyyy-MM-dd`) + the day's cumulative total in the
        /// catalog unit. Empty when the type is unsupported on the device or the
        /// unit string is unknown. 0-value days are skipped (no data → no post).
        public func dailyRows(
            forNutrientIdentifier identifier: String,
            wireUnit: String,
            from: Date,
            to: Date
        ) async throws -> [HealthKitDailyStatRow] {
            guard readPermitted() else { throw HealthKitReadPermission.NotAnswered() }
            guard let hkUnit = Self.hkUnit(forWireUnit: wireUnit) else {
                // Unknown wire unit — never send an unconvertible value.
                return []
            }
            guard let quantityType = HKObjectType.quantityType(
                forIdentifier: HKQuantityTypeIdentifier(rawValue: identifier)
            ) else {
                // SDK-Mismatch / unsupported dietary type — skip.
                return []
            }

            let anchor = await readableStart(startOfDay(for: from), of: quantityType, bucket: .day)
            let interval = DateComponents(day: 1)
            let endExclusive = startOfDay(for: nextDay(after: to))
            guard anchor < endExclusive else { return [] }
            let predicate = HKQuery.predicateForSamples(
                withStart: anchor,
                end: endExclusive,
                options: []
            )

            let collection = try await runStatisticsCollection(
                quantityType: quantityType,
                predicate: predicate,
                anchor: anchor,
                interval: interval
            )

            return Self.rows(
                from: collection,
                identifier: identifier,
                wireUnit: wireUnit,
                hkUnit: hkUnit,
                anchor: anchor,
                endExclusive: endExclusive,
                calendar: dayAnchorCalendar
            )
        }

        /// Resolves a nutrient catalog wire unit to its `HKUnit`. `mg`→milligram,
        /// `ug`→microgram, `ml`→millilitre. Mass stays in the metric unit — NEVER
        /// IU. Returns `nil` for an unknown string so the caller drops the type
        /// rather than posting an unconvertible value. `nonisolated` — pure.
        nonisolated static func hkUnit(forWireUnit wireUnit: String) -> HKUnit? {
            switch wireUnit {
            case "mg": HKUnit.gramUnit(with: .milli)
            case "ug": HKUnit.gramUnit(with: .micro)
            case "ml": HKUnit.literUnit(with: .milli)
            case "g": HKUnit.gram()
            case "kcal": HKUnit.kilocalorie()
            default: nil
            }
        }

        // MARK: - Internals

        func runStatisticsCollection(
            quantityType: HKQuantityType,
            predicate: NSPredicate,
            anchor: Date,
            interval: DateComponents
        ) async throws -> HKStatisticsCollection {
            try await withCheckedThrowingContinuation { continuation in
                let query = HKStatisticsCollectionQuery(
                    quantityType: quantityType,
                    quantitySamplePredicate: predicate,
                    options: .cumulativeSum,
                    anchorDate: anchor,
                    intervalComponents: interval
                )
                query.initialResultsHandler = { _, collection, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let collection else {
                        continuation.resume(throwing: HealthKitStatisticsError.noCollection)
                        return
                    }
                    continuation.resume(returning: collection)
                }
                store.execute(query)
            }
        }

        private func startOfDay(for date: Date) -> Date {
            dayAnchorCalendar.startOfDay(for: date)
        }

        /// B5 (1.4, R4 2.1) — `anchor`, moved past the bucket the readable
        /// boundary falls into when Apple Health shares only a recent window
        /// (``HealthReadWindow/wholeBucketStart(_:bucket:calendar:)``), asked
        /// through A3's adapter.
        func readableStart(_ anchor: Date, of type: HKQuantityType, bucket: Calendar.Component) async -> Date {
            let window = await HealthKitAuthorizedHistory(store: store).window(for: type)
            return window.wholeBucketStart(anchor, bucket: bucket, calendar: dayAnchorCalendar)
        }

        /// The day read's start, and the instant before which an empty day
        /// proves nothing (H2): `nil` with full access, the moved start under
        /// a limited window, `.distantFuture` when HealthKit could not say.
        func readableStartAndFloor(_ dayStart: Date, of type: HKQuantityType) async -> (start: Date, floor: Date?) {
            let window = await HealthKitAuthorizedHistory(store: store).window(for: type)
            let start = window.wholeBucketStart(dayStart, bucket: .day, calendar: dayAnchorCalendar)
            return (start, Self.unreadableBefore(window, readStart: start))
        }

        nonisolated static func unreadableBefore(_ window: HealthReadWindow, readStart: Date) -> Date? {
            switch window {
            case .unlimited: nil
            case .limited: readStart
            case .unknown: .distantFuture
            }
        }

        private func nextDay(after date: Date) -> Date {
            dayAnchorCalendar.date(byAdding: .day, value: 1, to: date) ?? date
        }

        /// Per-Identifier HK-Unit fuer die statistics-Sum-Query. Mirror der
        /// `HealthKitWireConverter.preferredUnit`-Tabelle, aber auf die 5
        /// cumulative types beschraenkt.
        nonisolated func hkUnit(for identifier: String) -> HKUnit {
            switch identifier {
            case "HKQuantityTypeIdentifierStepCount",
                 "HKQuantityTypeIdentifierFlightsClimbed",
                 "HKQuantityTypeIdentifierPushCount":
                .count()
            case "HKQuantityTypeIdentifierActiveEnergyBurned",
                 "HKQuantityTypeIdentifierBasalEnergyBurned":
                .kilocalorie()
            case "HKQuantityTypeIdentifierDistanceWalkingRunning",
                 "HKQuantityTypeIdentifierDistanceCycling",
                 "HKQuantityTypeIdentifierDistanceRowing",
                 "HKQuantityTypeIdentifierDistanceWheelchair":
                .meter()
            case "HKQuantityTypeIdentifierTimeInDaylight",
                 "HKQuantityTypeIdentifierAppleExerciseTime",
                 "HKQuantityTypeIdentifierAppleStandTime":
                .minute()
            default:
                .count()
            }
        }

        /// `yyyy-MM-dd` in user-TZ. Locked v1.4.30 §12. `nonisolated`, weil
        /// reine Berechnung — Tests ohne Service-Instanz koennen den Helper
        /// gegen die contract-locked Beispiele aus den 08-locked-contracts
        /// asserten.
        public nonisolated static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
            let formatter = dayKeyFormatter
            // Calendar drives the TZ — die TZ wird vom Calendar uebernommen,
            // damit "user-TZ" wirklich vom Caller injectable ist (z.B. Tests
            // mit `Europe/Berlin` calendar explicit).
            formatter.timeZone = calendar.timeZone
            return formatter.string(from: date)
        }

        /// ISO-8601-style `yyyy-MM-dd` formatter. `locale = en_US_POSIX` damit
        /// die Tagesstrings nicht durch User-Locale-Settings drift (locked
        /// contract bestaeht auf der numerischen Form, unabhaengig von
        /// Calendar-Lokalisierung).
        nonisolated static var dayKeyFormatter: DateFormatter {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            return f
        }
    }

    public enum HealthKitStatisticsError: Error, Sendable, Equatable {
        case noCollection
    }

    /// The nutrient sync coordinator queries HK through the
    /// ``NutrientDailyRowsProviding`` seam; the concrete service already exposes
    /// the matching `dailyRows(forNutrientIdentifier:wireUnit:from:to:)`.
    extension HealthKitStatisticsService: NutrientDailyRowsProviding {
        public func dayCalendar() async -> Calendar {
            dayAnchorCalendar
        }

        /// The nutrient read moves its start under a limited window the same
        /// way (``readableStartAndFloor(_:of:)``).
        public func unreadableBefore(forNutrientIdentifier identifier: String, from: Date) async -> Date? {
            guard let type = HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: identifier)) else {
                return nil
            }
            return await readableStartAndFloor(dayAnchorCalendar.startOfDay(for: from), of: type).floor
        }
    }

#endif
