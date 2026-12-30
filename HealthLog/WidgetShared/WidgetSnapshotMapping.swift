import Foundation

/// **Pure medications/intakes → `WidgetSnapshot` map.**
///
/// Deterministic given `(medications, derivedIntakes, now, calendar)` so
/// the widget snapshot stays unit-testable without a store or network. The
/// app's `WidgetSnapshotWriter` calls this with the live store's
/// `derivedTodayIntakes` (server-emitted unioned with synthesised
/// placeholders); the timeline-mapping tests call it with fixtures.
///
/// Shared by both targets (Foundation-only). The next dose reuses the same
/// ``MedicationLiveActivityPlan/doseToSurface`` decision that drives the
/// Live Activity, so the dose the banner shows and the dose the widget
/// shows agree.
///
/// **Why `derivedIntakes`, not the raw server intakes:** the derive step
/// (`MedicationsStore.deriveTodayIntakes`) lives on the app-only store
/// type and can't compile in the extension. The caller (app) does the
/// derivation once and hands the result here, keeping this mapper
/// dependency-free and shareable.
public extension WidgetSnapshot {
    /// Build a snapshot from the medication universe + the already-derived
    /// today's-intakes the app renders.
    ///
    /// - `nextDose` reuses ``MedicationLiveActivityPlan/doseToSurface`` so
    ///   the widget surfaces exactly the dose the Live Activity would —
    ///   soonest due / currently-overdue, active + notifications-on,
    ///   not yet taken/skipped.
    /// - `compliance` carries TWO things: the today-count (`scheduled`/`taken`
    ///   from the passed `derivedIntakes` — the literal "x/y doses" centre
    ///   label, matching the in-app today rows) PLUS the SERVER ledger
    ///   adherence percentage (`serverCompliancePercent`, the same value the
    ///   in-app card/`LedgerHistorySection` paint), which the ring ARC tracks
    ///   so the widget never recomputes a parallel adherence number. The caller
    ///   (`WidgetSnapshotWriter`/`AppContainer+Widgets`) supplies the server
    ///   percent from the store's `complianceCardSnapshots`; `nil` when that
    ///   value hasn't loaded (cold/offline) → the ring falls back to the
    ///   today-count fraction.
    /// - `resolvedElsewhere` are doses of other days that are done (a weekly
    ///   dose taken a day early, last night's late dose). They are not in
    ///   today's rows and not counted; without them the widget named them as
    ///   open (#366).
    /// - `timeFormatRaw` is the app's resolved `HLTimeFormat` raw value so the
    ///   widget renders dose times with the SAME clock the app does.
    static func make(
        medications: [Medication],
        derivedIntakes: [MedicationIntake],
        resolvedElsewhere: [MedicationIntake] = [],
        serverCompliancePercent: Int? = nil,
        recentMood: RecentMood? = nil,
        timeFormatRaw: String = "AUTO",
        now: Date = .now,
        calendar: Calendar = .current
    ) -> WidgetSnapshot {
        // v1.39.1 — a medication kept as a record has no dose here.
        let derivedIntakes = MedicationIntake.excludingUntrackedMedications(derivedIntakes, medications: medications)
        let scheduled = derivedIntakes.count
        let taken = derivedIntakes.filter { $0.status == .taken }.count

        let dose = MedicationLiveActivityPlan.doseToSurface(
            medications: medications,
            intakes: derivedIntakes + resolvedElsewhere,
            now: now,
            calendar: calendar
        )

        let next = dose.map { activity in
            NextDose(
                medicationId: activity.medicationId,
                medicationName: activity.medicationName,
                doseText: activity.doseText,
                scheduledAt: activity.scheduledFireDate
            )
        }
        return WidgetSnapshot(
            nextDose: next,
            compliance: ComplianceSummary(
                scheduled: scheduled,
                taken: taken,
                serverCompliancePercent: serverCompliancePercent
            ),
            recentMood: recentMood,
            timeFormatRaw: timeFormatRaw,
            upcomingDoses: upcomingOpenDoses(
                medications: medications,
                intakes: derivedIntakes + resolvedElsewhere,
                excluding: next,
                now: now,
                calendar: calendar
            ),
            generatedAt: now
        )
    }

    /// How far ahead ``upcomingDoses`` looks: one day, so an evening
    /// snapshot carries the morning.
    static let upcomingHorizon: TimeInterval = 24 * 60 * 60
    /// At most this many slots; a widget never needs more within a day.
    static let upcomingLimit = 8

    /// M11 — the open slots after `now` within ``upcomingHorizon``, by the
    /// same gates as ``MedicationLiveActivityPlan/doseToSurface`` (active,
    /// notifications on, intake actions offered, owed, not yet resolved),
    /// without the surfaced dose itself.
    static func upcomingOpenDoses(
        medications: [Medication],
        intakes: [MedicationIntake],
        excluding surfaced: NextDose?,
        now: Date,
        calendar: Calendar
    ) -> [NextDose] {
        let horizon = now.addingTimeInterval(upcomingHorizon)
        var doses: [NextDose] = []
        for medication in medications
            where medication.countsAsActive && medication.notificationsEnabled && medication.offersIntakeActions
        {
            let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: calendar.timeZone, now: now)
            for entry in medication.schedule.entries {
                for occurrence in MedicationRecurrenceEngine.occurrences(in: now ... horizon, entry: entry, context: context)
                    where occurrence.at > now
                    && MedicationLiveActivityPlan.isOwed(fire: occurrence.at, medication: medication)
                    && !MedicationLiveActivityPlan.isResolved(
                        medicationId: medication.id,
                        scheduledFor: occurrence.at,
                        intakes: intakes,
                        calendar: calendar
                    )
                {
                    if let surfaced, surfaced.medicationId == medication.id,
                       abs(surfaced.scheduledAt.timeIntervalSince(occurrence.at)) < 60 { continue }
                    if doses.contains(where: { $0.medicationId == medication.id && $0.scheduledAt == occurrence.at }) {
                        continue
                    }
                    doses.append(NextDose(
                        medicationId: medication.id,
                        medicationName: medication.name,
                        doseText: medication.shownDose,
                        scheduledAt: occurrence.at
                    ))
                }
            }
        }
        return Array(doses.sorted { $0.scheduledAt < $1.scheduledAt }.prefix(upcomingLimit))
    }

    /// M11 — the dose the next-dose widget names at `date`: the surfaced
    /// ``nextDose`` while it is open, else the soonest open upcoming slot
    /// whose surface window (``MedicationLiveActivityPlan/leadWindow`` ahead
    /// of it, ``MedicationLiveActivityPlan/overdueGrace`` after) holds
    /// `date`. `settled` says a tap already took care of a dose.
    func surfacedDose(at date: Date, settled: (NextDose) -> Bool = { _ in false }) -> NextDose? {
        if let nextDose, !settled(nextDose) { return nextDose }
        return upcomingDoses.first { dose in
            !settled(dose)
                && date >= dose.scheduledAt.addingTimeInterval(-MedicationLiveActivityPlan.leadWindow)
                && date <= dose.scheduledAt.addingTimeInterval(MedicationLiveActivityPlan.overdueGrace)
        }
    }

    /// M11 — the moments after `now` at which ``surfacedDose(at:settled:)``
    /// can change or a slot comes due: each upcoming slot's surface start and
    /// its due time.
    func upcomingFrameDates(after now: Date) -> [Date] {
        let dates = upcomingDoses.flatMap {
            [$0.scheduledAt.addingTimeInterval(-MedicationLiveActivityPlan.leadWindow), $0.scheduledAt]
        }
        return Array(Set(dates.filter { $0 > now })).sorted()
    }
}

// MARK: - Latest-measurement glance

public extension WidgetSnapshot.LatestMeasurement {
    /// Build the latest-measurement glance from a domain `Measurement`,
    /// formatting the value EXACTLY like the in-app dashboard tile does (same
    /// `MetricKindDescriptor` format-style routing + the user's unit
    /// preference) so the widget shows the SAME string the app surfaces. The
    /// title + SF Symbol resolve through the shared descriptor catalog (compiled
    /// into the widget target via `HealthLog/Models`). `nil` in → `nil` glance.
    static func make(
        from measurement: Measurement?,
        units: UnitPreferences = .standard
    ) -> WidgetSnapshot.LatestMeasurement? {
        guard let measurement else { return nil }
        let descriptor = measurement.kind.descriptor
        return WidgetSnapshot.LatestMeasurement(
            kindRaw: measurement.kind.rawValue,
            title: String(localized: descriptor.title),
            formattedValue: formattedValue(for: measurement, units: units),
            unit: unitSuffix(for: measurement.kind, units: units),
            symbol: descriptor.sfSymbol,
            recordedAt: measurement.recordedAt
        )
    }

    /// The unit-aware suffix for a kind (mirrors `DashboardMetric.unitSuffix`):
    /// the account's display unit for a converted family, else the
    /// descriptor's canonical unit label.
    private static func unitSuffix(for kind: MetricKind, units: UnitPreferences) -> String {
        units.transform(for: kind).suffix ?? String(localized: kind.descriptor.unitLabel)
    }

    /// Unit-aware primary value string, mirroring `DashboardMetric.formatted
    /// Primary(units:)` for the re-unitable families and the descriptor
    /// `FormatStyle` routing for everything else — so the widget renders the
    /// SAME string the tile does. Non-finite guards mirror the tile's gates.
    private static func formattedValue(for measurement: Measurement, units: UnitPreferences) -> String {
        let kind = measurement.kind
        switch kind.unitFamily {
        case .bloodPressure:
            guard case let .bloodPressure(sys, dia) = measurement.value, sys.isFinite, dia.isFinite else {
                let v = units.convertBloodPressure(measurement.primaryValue)
                guard units.bloodPressure != .mmHg else { return v.safeServerIntString() }
                guard v.isFinite else { return "—" }
                return v.formatted(.number.precision(.fractionLength(1)))
            }
            let sValue = units.convertBloodPressure(sys)
            let dValue = units.convertBloodPressure(dia)
            guard units.bloodPressure != .mmHg else {
                return Double.safeServerBPString(systolic: sValue, diastolic: dValue)
            }
            return "\(sValue.formatted(.number.precision(.fractionLength(1))))/\(dValue.formatted(.number.precision(.fractionLength(1))))"
        case .none:
            return formattedByStyle(measurement.primaryValue, style: kind.descriptor.formatStyle)
        case .some:
            // The one account-unit formatter the tile uses.
            return MetricValueFormatter.account(measurement.primaryValue, kind: kind, units: units) { converted in
                formattedByStyle(converted, style: kind.descriptor.formatStyle)
            }
        }
    }

    /// Descriptor-`FormatStyle` routing for non-re-unitable kinds — a verbatim
    /// mirror of `DashboardMetric.formattedPrimary()` for a single scalar.
    private static func formattedByStyle(_ value: Double, style: MetricKindDescriptor.FormatStyle) -> String {
        // Reject non-finite at the gate; route every integer
        // conversion through `Int(safeServer:)` so a finite-but-out-of-range
        // value em-dashes instead of trapping.
        guard value.isFinite else { return "—" }
        switch style {
        case .integer:
            return value.safeServerIntString()
        case .decimal1:
            return value.formatted(.number.precision(.fractionLength(1)))
        case .decimal2:
            return value.formatted(.number.precision(.fractionLength(0 ... 2)))
        case .bloodPressureCompound:
            return value.safeServerIntString()
        case .durationHM:
            return value.safeServerSleepDurationHM
        case .groupedInteger:
            return value.safeServerGroupedIntString
        case .signedDecimal1:
            return MetricKindDescriptor.formatSignedDecimal1(value)
        }
    }
}

// MARK: - Personal Health Score glance

public extension WidgetSnapshot.HealthScoreGlance {
    /// Build the score glance from the server `HealthScore`. Mirrors the value +
    /// the server-authoritative `displayBand` (the same band the in-app Dashboard
    /// tile + Insights surfaces colour the score by) verbatim — never recomputes
    /// the number. `nil` in → `nil` glance (no score loaded yet).
    /// `asOf` is when the server gave it, not when it was drawn from the disk.
    static func make(from score: HealthScore?, asOf: Date = .now) -> WidgetSnapshot.HealthScoreGlance? {
        guard let score else { return nil }
        return WidgetSnapshot.HealthScoreGlance(
            score: score.score,
            band: score.displayBand?.rawValue,
            resolvedAt: asOf,
            // v1.35.0 — mirrored, never derived. A missing flag on the
            // wire means the server did not say, and an untold flag must not
            // travel into the widget as a claim about the account.
            configured: score.runsOnChosenComposition
        )
    }
}
