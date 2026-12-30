import Foundation

// MARK: - Phone-side WatchSnapshot builder

//
// **watchOS companion.** Pure map from the app's medication
// universe + already-derived today's-intakes (the same
// `MedicationsStore.derivedTodayIntakes` the widgets read) onto the
// thin `WatchSnapshot` the phone pushes to the watch. References the app
// `Models` types, so it lives in the app target only — `WatchPayload.swift`
// (shared with the watch) stays Models-free.
//
// Deterministic given its inputs, so it's unit-testable without a store or
// network (mirrors `WidgetSnapshotMapping`).

extension WatchSnapshot {
    /// Build the watch snapshot from the medication list + today's derived
    /// intakes + the latest mood + sign-in state.
    ///
    /// - `doses` carries today's intakes mapped to their medication's name
    ///   / dose text, soonest-first, each tagged taken / actionable /
    ///   injection. The `id` is the derived intake id (real or
    ///   `synth:`-prefixed) so the watch echoes it back into
    ///   `WatchAction.markIntake` and the phone routes through
    ///   `MedicationsStore.markIntakeQuick` (the clamped quick-mark path).
    /// - `recentMoodScore` is non-nil only when the day carries a mood the
    ///   build can name (the watch's mood page shows "logged" vs. its prompt).
    ///   `recentMoods` is the loaded mood window, not one pre-picked entry:
    ///   picking is this builder's job, and it is the one-slot rule the Home
    ///   widget applies (``MoodEntry/latestNameable(_:)``).
    /// - `openBefore` are yesterday's doses still open: listed while their
    ///   time is not over, never counted. `resolvedElsewhere` are doses of
    ///   other days that are done (#366).
    static func make(
        medications: [Medication],
        derivedIntakes: [MedicationIntake],
        openBefore: [MedicationsStore.EarlierDose] = [],
        resolvedElsewhere: [MedicationIntake] = [],
        recentMoods: [MoodEntry],
        moodCountToday: Int = 0,
        signedIn: Bool,
        healthScore: WatchSnapshot.HealthScoreGlance? = nil,
        latestMeasurement: WatchSnapshot.LatestMeasurement? = nil,
        units: UnitPreferences = .standard,
        ownerHash: String? = nil,
        dosesAsOf: Date? = nil,
        extras: WatchSnapshotExtras? = nil,
        serverDoseState: Bool = MedicationServerResolvedSlots.isAvailable(),
        now: Date = .now,
        calendar: Calendar = .person
    ) -> WatchSnapshot {
        let medsByID = Dictionary(
            medications.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // v1.39.1 — a medication kept as a record has no dose on the watch.
        let derivedIntakes = MedicationIntake.excludingUntrackedMedications(derivedIntakes, medications: medications)
        let earlier = Dictionary(openBefore.map { ($0.intake.id, $0.asOf ?? .distantPast) }, uniquingKeysWith: { first, _ in first })
        let rows = openBefore.map(\.intake).filter { medsByID[$0.medicationId]?.offersIntakeActions == true } + derivedIntakes

        // #364: the dose the phone widget names in this moment.
        let surfaced = MedicationLiveActivityPlan.doseToSurface(
            medications: medications, intakes: rows + resolvedElsewhere, now: now, calendar: calendar
        )
        let nextDoseID = surfaced.flatMap { dose in
            rows.first {
                $0.medicationId == dose.medicationId && Self.isSlot($0, at: dose.scheduledFireDate, calendar: calendar)
            }?.id
        }

        let doses: [Dose] = rows
            .sorted { $0.scheduledAt < $1.scheduledAt }
            .map { intake in
                let med = medsByID[intake.medicationId]
                let isOpen = intake.status != .taken && intake.status != .skipped
                let limits = isOpen ? med.map { Self.limits(of: intake, medication: $0, now: now, calendar: calendar) } : nil
                return Dose(
                    id: intake.id,
                    medicationName: med?.name ?? "",
                    doseText: med?.shownDose ?? "",
                    scheduledAt: intake.scheduledAt,
                    isTaken: intake.status == .taken,
                    // Actionable = anything not yet resolved as taken/skipped
                    // (pending, overdue, snoozed) — the rows the watch acts on.
                    isActionable: isOpen,
                    isInjection: med?.trackInjectionSites == true,
                    openUntil: limits?.openUntil, snoozedUntil: intake.status == .snoozed ? intake.snoozedUntil : nil,
                    phase: Self.phase(of: intake, serverDoseState: serverDoseState),
                    isReminded: med.map { Self.isReminded(at: intake.scheduledAt, medication: $0) },
                    medicationID: intake.medicationId,
                    isFromDayBefore: earlier[intake.id] == nil ? nil : true,
                    asOf: earlier[intake.id], takeableUntil: limits?.takeableUntil
                )
            }
            .filter { $0.isFromDayBefore != true || now <= $0.nameableUntil }

        // Audit B-4 (fix round 1) — the same one-slot rule as the widget, which
        // the old comment claimed and the old code did not obey: the latest
        // entry OF TODAY whose level this build can name. Reading only the
        // newest row let a single unnameable entry blank a complication whose
        // real reading was an hour older and still on the mood screen. `nil`
        // stays the honest "no mood logged today" — the rule reaches past the
        // sentinel, it never reaches past midnight and never invents a middle.
        let recentMoodScore: Int? = MoodEntry.latestNameable(
            recentMoods.filter { calendar.isDate($0.recordedAt, inSameDayAs: now) }
        )?.score

        return WatchSnapshot(
            doses: doses,
            scheduledCount: derivedIntakes.count,
            takenCount: derivedIntakes.count(where: { $0.status == .taken }),
            recentMoodScore: recentMoodScore,
            moodCountToday: max(0, moodCountToday),
            signedIn: signedIn,
            healthScore: healthScore,
            latestMeasurement: latestMeasurement,
            glucoseUnit: WatchGlucoseUnit(units.glucose),
            weightUnit: WatchWeightUnit(units.weight),
            bloodPressureUnit: WatchBloodPressureUnit(units.bloodPressure),
            // #191: the wrist names the phone's snooze span.
            snoozeMinutes: MedicationSnooze.minutes,
            generatedAt: now,
            // H2: the doses' own age, apart from the build time.
            dosesAsOf: dosesAsOf,
            ownerHash: signedIn ? ownerHash : nil,
            nextDoseID: nextDoseID,
            extras: signedIn ? extras : nil, timeZoneIdentifier: signedIn ? calendar.timeZone.identifier : nil
        )
    }

    /// At most this many doses of the next day.
    static let maxUpcomingDoses = 24

    /// **#366 (F9) — the doses of the next account day.** The watch knew
    /// only today's, so after midnight the morning dose was missing until the
    /// phone sent again. Same gates as the phone widget's upcoming doses, but
    /// a medication without reminders is named too (``Dose/isReminded``).
    ///
    /// The id is the placeholder's, which carries medication and slot: a tap
    /// on it books that slot through the same path as any other.
    static func upcomingDoses(
        medications: [Medication], intakes: [MedicationIntake], now: Date, calendar: Calendar
    ) -> [Dose] {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: 1, to: today),
              let end = calendar.date(byAdding: .day, value: 2, to: today) else { return [] }
        var doses: [Dose] = []
        for medication in medications where medication.countsAsActive && medication.offersIntakeActions {
            let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: calendar.timeZone, now: now)
            let slots = medication.schedule.entries
                .flatMap { entry in
                    MedicationRecurrenceEngine.occurrences(in: start ... end, entry: entry, context: context).map { ($0, entry) }
                }
                .filter { $0.0.at < end && MedicationLiveActivityPlan.isOwed(fire: $0.0.at, medication: medication) }
            for (slot, entry) in slots
                where !doses.contains(where: { $0.medicationID == medication.id && abs($0.scheduledAt.timeIntervalSince(slot.at)) < 60 })
                && !MedicationLiveActivityPlan.isResolved(
                    medicationId: medication.id, scheduledFor: slot.at, intakes: intakes, calendar: calendar
                )
            {
                doses.append(Dose(
                    id: MedicationIntake.synthesizedPlaceholderID(medicationId: medication.id, scheduledAt: slot.at),
                    medicationName: medication.name,
                    doseText: medication.shownDose,
                    scheduledAt: slot.at,
                    isTaken: false,
                    isActionable: true,
                    isInjection: medication.trackInjectionSites == true,
                    openUntil: slot.graceUntil,
                    isReminded: isReminded(at: slot.at, medication: medication),
                    medicationID: medication.id,
                    takeableUntil: MedicationLiveActivityPlan.takeableUntil(
                        slot, entry: entry, medication: medication, intakes: intakes, context: context, calendar: calendar
                    )
                ))
            }
        }
        return Array(doses.sorted { $0.scheduledAt < $1.scheduledAt }.prefix(maxUpcomingDoses))
    }

    /// The doses the plan has in `span` that are still in their time at
    /// `now`, as open rows. The gates of ``upcomingDoses``.
    static func plannedDoses(medications: [Medication], in span: Range<Date>, now: Date, timeZone: TimeZone) -> [MedicationIntake] {
        medications.filter { $0.countsAsActive && $0.offersIntakeActions }.flatMap { medication in
            let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: timeZone, now: now)
            let slots = medication.schedule.entries
                .flatMap { MedicationRecurrenceEngine.occurrences(in: span.lowerBound ... span.upperBound, entry: $0, context: context) }
                .filter { span.contains($0.at) && now <= $0.graceUntil && MedicationLiveActivityPlan.isOwed(
                    fire: $0.at,
                    medication: medication
                ) }
            return Set(slots.map(\.at)).map {
                MedicationIntake(
                    id: MedicationIntake.synthesizedPlaceholderID(medicationId: medication.id, scheduledAt: $0),
                    medicationId: medication.id, scheduledAt: $0, status: .pending
                )
            }
        }
    }

    /// ``Dose/nameableUntil`` of a row.
    static func nameableUntil(_ intake: MedicationIntake, medication: Medication, now: Date, timeZone: TimeZone) -> Date {
        Dose(
            id: intake.id, medicationName: "", doseText: "", scheduledAt: intake.scheduledAt, isTaken: false, isActionable: true,
            isInjection: false,
            openUntil: limits(
                of: intake, medication: medication, now: now, calendar: dayCalendar(accountTimeZone: timeZone)
            ).openUntil,
            snoozedUntil: intake.status == .snoozed ? intake.snoozedUntil : nil
        ).nameableUntil
    }

    /// The last moment a take of this row counts, a snooze included; four
    /// hours for a dose no schedule entry has.
    static func takeableUntil(_ intake: MedicationIntake, medication: Medication, now: Date, timeZone: TimeZone) -> Date {
        let limit = limits(
            of: intake, medication: medication, now: now, calendar: dayCalendar(accountTimeZone: timeZone)
        ).takeableUntil ?? intake.slotAt.addingTimeInterval(4 * 60 * 60)
        return max(limit, nameableUntil(intake, medication: medication, now: now, timeZone: timeZone))
    }

    /// The medications a widget can be set to, by name.
    static func medicationNames(_ medications: [Medication]) -> [WatchMedicationName] {
        medications
            .filter { $0.countsAsActive && $0.tracksIntake }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .prefix(40)
            .map { WatchMedicationName(id: $0.id, name: $0.name) }
    }
}

// MARK: - What the phone widget knows about a dose (#364)

private extension WatchSnapshot {
    /// Whether `intake` is the row of the slot at `instant`, by the minute
    /// (`MedicationLiveActivityPlan.isResolved`'s match).
    static func isSlot(_ intake: MedicationIntake, at instant: Date, calendar: Calendar) -> Bool {
        calendar.isDate(intake.doseState?.slotInstant ?? intake.scheduledAt, equalTo: instant, toGranularity: .minute)
    }

    /// The end of the schedule's own grace for this slot and the last moment
    /// to take it, the limits `MedicationLiveActivityPlan.openOccurrence`
    /// applies. `nil` when no schedule entry has this slot; the watch then
    /// uses its default.
    static func limits(
        of intake: MedicationIntake, medication: Medication, now: Date, calendar: Calendar
    ) -> (openUntil: Date?, takeableUntil: Date?) {
        let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: calendar.timeZone, now: now)
        let slot = intake.doseState?.slotInstant ?? intake.scheduledAt
        let found = medication.schedule.entries.compactMap { entry -> (Date, Date)? in
            guard let occurrence = MedicationRecurrenceEngine.nextOccurrence(
                after: slot.addingTimeInterval(-60), entry: entry, context: context
            ), isSlot(intake, at: occurrence.at, calendar: calendar) else { return nil }
            return (occurrence.graceUntil, MedicationLiveActivityPlan.takeableUntil(
                occurrence, entry: entry, medication: medication, intakes: [intake], context: context, calendar: calendar
            ))
        }
        return (found.map(\.0).max(), found.map(\.1).max())
    }

    /// The gates of `MedicationLiveActivityPlan.doseToSurface` that do not
    /// depend on the time.
    static func isReminded(at slot: Date, medication: Medication) -> Bool {
        medication.countsAsActive && medication.notificationsEnabled && medication.offersIntakeActions
            && MedicationLiveActivityPlan.isOwed(fire: slot, medication: medication)
    }

    /// The dose's phase on the wire: snoozed, or the server's own word.
    static func phase(of intake: MedicationIntake, serverDoseState: Bool) -> String? {
        switch intake.status {
        case .snoozed: return Dose.snoozedPhase
        case .missed: return MedicationDosePhase.missed.rawValue
        case .taken, .skipped, .pending, .unknown: break
        }
        guard serverDoseState, let state = intake.doseState else { return nil }
        return MedicationDosePhase(wire: state.state, takenLate: state.takenLate)?.rawValue
    }
}

extension WatchSnapshot {
    /// The calendar "today" means on the watch: the account zone, the same one
    /// the medication day is anchored on, so mood and doses roll over together.
    static func dayCalendar(accountTimeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = accountTimeZone
        return calendar
    }
}

// MARK: - Glance builders (app-only; reference Models)

extension WatchSnapshot.HealthScoreGlance {
    /// Build the watch score glance from the server `HealthScore`. Mirrors the
    /// value + the server-authoritative `displayBand` verbatim (`nil` when the
    /// server sent none) — never recomputes the number (server-first). `nil` in
    /// → `nil` glance.
    static func make(from score: HealthScore?, asOf: Date? = nil) -> WatchSnapshot.HealthScoreGlance? {
        guard let score else { return nil }
        return WatchSnapshot.HealthScoreGlance(
            score: score.score,
            band: score.displayBand?.rawValue,
            asOf: asOf
        )
    }
}

extension WatchSnapshot.LatestMeasurement {
    /// Build the watch latest-measurement glance from a domain `Measurement`,
    /// formatting `value` EXACTLY like the iOS widget's
    /// `WidgetSnapshot.LatestMeasurement` (which mirrors the dashboard tile) so
    /// the watch shows the SAME string. Reuses the iOS glance builder and copies
    /// its fields across — one formatting path, no drift. `nil` in → `nil` glance.
    static func make(
        from measurement: Measurement?,
        units: UnitPreferences = .standard
    ) -> WatchSnapshot.LatestMeasurement? {
        WidgetSnapshot.LatestMeasurement.make(from: measurement, units: units).map(Self.init)
    }

    init(_ glance: WidgetSnapshot.LatestMeasurement) {
        self.init(
            kindRaw: glance.kindRaw,
            title: glance.title,
            formattedValue: glance.formattedValue,
            unit: glance.unit,
            symbol: glance.symbol,
            recordedAt: glance.recordedAt
        )
    }
}

extension WatchReading {
    /// The phone widget's glance of one kind, as the wrist gets it.
    init(_ glance: WidgetSnapshot.MetricGlance) {
        self.init(
            latest: WatchSnapshot.LatestMeasurement(glance.latest),
            trend: glance.trend.map { Point(at: $0.date, value: $0.value) }
        )
    }

    var glance: WidgetSnapshot.MetricGlance {
        WidgetSnapshot.MetricGlance(
            kindRaw: latest.kindRaw, title: latest.title, symbol: latest.symbol,
            formattedValue: latest.formattedValue, unit: latest.unit, recordedAt: latest.recordedAt,
            trend: trend.map { WidgetSnapshot.MetricGlance.TrendPoint(date: $0.at, value: $0.value) }
        )
    }

    /// The readings of the loaded page on top of `known` (what the wrist had).
    /// By the phone widget's own rule: a page that may be cut off, or none
    /// loaded yet, keeps the kinds it lacks; a complete one is the truth.
    static func current(
        page: [Measurement], known: [WatchReading], pageIsComplete: Bool, deletedKinds: Set<String>, units: UnitPreferences
    ) -> [WatchReading] {
        selected(from: WidgetSnapshot.MetricGlance.merged(
            stored: known.map(\.glance),
            fresh: WidgetSnapshot.MetricGlance.makeAll(from: page, units: units, maxPoints: maxPoints),
            pageMayBeTruncated: !pageIsComplete,
            discarding: deletedKinds,
            maxPoints: maxPoints
        ).map(WatchReading.init))
    }
}

extension WatchValueKind {
    /// Every metric "My value" can offer that `readings` lacks, named as the
    /// readings are.
    static func withoutReading(in readings: [WatchReading]?) -> [WatchValueKind]? {
        guard let readings else { return nil }
        let present = Set(readings.map(\.id))
        return MetricKind.allCases
            .filter { !$0.isUnknown && !$0.isCumulative && $0 != .mood && !present.contains($0.rawValue) }
            .map { WatchValueKind(id: $0.rawValue, title: String(localized: $0.descriptor.title), symbol: $0.descriptor.sfSymbol) }
    }
}

extension WatchGlucoseUnit {
    /// The account unit onto the wire token. Exhaustive, so a new
    /// app unit asks for its watch arm instead of falling back silently.
    init(_ unit: GlucoseUnit) {
        switch unit {
        case .mgdL: self = .mgdL
        case .mmolL: self = .mmolL
        }
    }
}

extension WatchWeightUnit {
    init(_ unit: WeightUnit) {
        switch unit {
        case .kg: self = .kg
        case .lb: self = .lb
        }
    }
}

extension WatchBloodPressureUnit {
    init(_ unit: BloodPressureUnit) {
        switch unit {
        case .mmHg: self = .mmHg
        case .kPa: self = .kPa
        }
    }
}

extension WatchIntakeStatus {
    /// Bridge to the app's `IntakeStatus`. Exhaustive on purpose:
    /// the former `IntakeStatus(rawValue:) ?? .taken` could not fire while the
    /// two enums agreed, but the day a Watch status is added that the phone's
    /// enum lacks, a coalesce to `.taken` would count a dose nobody took. The
    /// compiler now asks for the arm instead.
    var intakeStatus: IntakeStatus {
        switch self {
        case .taken: .taken
        case .skipped: .skipped
        case .snoozed: .snoozed
        }
    }
}

extension WatchMeasurementKind {
    /// Bridge to the app's `MetricKind` (rawValues are bit-identical for the
    /// four quick-capture kinds).
    var metricKind: MetricKind {
        MetricKind(rawValue: rawValue) ?? .weight
    }

    /// Build the canonical `MeasurementValue` for this kind from the wrist's
    /// primary scalar + optional BP diastolic. Blood pressure folds the pair
    /// into the `.bloodPressure` case; every other kind is a `.scalar`.
    func measurementValue(value: Double, secondary: Double?) -> MeasurementValue {
        switch self {
        case .bloodPressure:
            .bloodPressure(systolic: value, diastolic: secondary ?? 0)
        case .weight, .glucose, .pulse:
            .scalar(value)
        }
    }
}

extension MedicationsStore.WriteOutcome {
    /// WW/F2 — map the store's tri-state write outcome onto the thin
    /// ``WatchAckOutcome`` the phone sends back to the watch:
    /// `.success` → `saved` (landed), `.queued` → `queued` (durably in the
    /// Outbox, will sync), `.failed` → `failed` (nothing landed).
    var watchAckOutcome: WatchAckOutcome {
        switch self {
        case .success: .saved
        case .queued: .queued
        case .failed: .failed
        }
    }
}

// MARK: - Doses of earlier days (#386)

extension WatchSnapshot {
    /// The doses before today's day that the phone knows as taken or skipped,
    /// newest last: from the rows of other days, and from what this phone and
    /// the confirmation pushes noted since, which is the later word.
    static func settledBefore(
        rows: [MedicationIntake], ledger: [ResolvedDose], now: Date, calendar: Calendar
    ) -> [WatchSettledDose]? {
        let days = now.addingTimeInterval(-WatchDoseTracker.answerExpected) ..< calendar.startOfDay(for: now)
        let fromRows = rows.filter { $0.status == .taken || $0.status == .skipped }.map {
            WatchSettledDose(dose: .init(medicationID: $0.medicationId, slot: $0.slotAt), isTaken: $0.status == .taken)
        }
        // One that still waits to be sent can be given up.
        let noted = ledger.filter { !$0.isAwaitingUpload }.map {
            WatchSettledDose(dose: .init(medicationID: $0.medicationId, slot: $0.slotAt), isTaken: $0.wasTaken)
        }
        var settled: [WatchSettledDose] = []
        for entry in (fromRows + noted).reversed()
            where days.contains(entry.dose.slot) && !settled.contains(where: { $0.dose.isSameSlot(as: entry.dose) })
        {
            settled.append(entry)
        }
        guard !settled.isEmpty else { return nil }
        return settled.sorted { ($0.dose.slot, $0.dose.medicationID) < ($1.dose.slot, $1.dose.medicationID) }.suffix(settledLimit)
    }

    private static let settledLimit = 40
}
