import Foundation

/// **Pure medications/intakes → `WidgetSnapshot` map.**
///
/// Deterministic given `(medications, derivedIntakes, now, calendar)` so
/// the widget snapshot stays unit-testable without a store or network. The
/// app's `WidgetSnapshotWriter` calls this with the live store's
/// `derivedTodayIntakes` (server-emitted unioned with synthesised
/// placeholders); the timeline-mapping tests call it with fixtures.
///
/// Shared by both targets (Foundation-only). A due dose is read by the gates
/// and the windows of ``MedicationLiveActivityPlan``, so the dose the banner
/// shows and the dose the widget shows agree.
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
    /// - `nextDose` follows ``surfacedDose(at:settled:)`` like every later
    ///   frame: the dose the Live Activity shows while one is due, and one
    ///   that is overdue but still to be taken after that.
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

        let open = openDoses(
            medications: medications, intakes: derivedIntakes + resolvedElsewhere, now: now, calendar: calendar
        )
        let next = surfacedDose(among: open, at: now)
        return WidgetSnapshot(
            nextDose: next,
            compliance: ComplianceSummary(
                scheduled: scheduled,
                taken: taken,
                serverCompliancePercent: serverCompliancePercent
            ),
            recentMood: recentMood,
            timeFormatRaw: timeFormatRaw,
            upcomingDoses: bounded(open.filter { $0 != next }, at: now),
            doseDetail: DoseDetail.make(
                medications: medications,
                countedIntakes: derivedIntakes,
                intakes: derivedIntakes + resolvedElsewhere,
                reminded: open,
                now: now,
                calendar: calendar
            ),
            generatedAt: now
        )
    }

    /// How far ahead ``upcomingDoses`` looks: one day, so an evening
    /// snapshot carries the morning.
    static let upcomingHorizon: TimeInterval = 24 * 60 * 60
    /// A bound against a broken plan, before and after now, far above what a
    /// day holds. A slot cut off here is one no widget knows of: with eight,
    /// the evening snapshot of someone with ten morning doses said "nothing
    /// due" about the last two.
    static let upcomingLimit = 64
    /// How long a weekly dose can be taken after its time.
    private static let overdueReach: TimeInterval = 4 * 24 * 60 * 60

    /// Every dose nobody took care of that can still be taken, and those of
    /// the next day, soonest first; by the gates of
    /// ``MedicationLiveActivityPlan/doseToSurface`` (active, notifications on,
    /// intake actions offered, owed, not yet resolved). `withoutReminders`
    /// asks for the medications the widget names only when it is set to one
    /// of them.
    static func openDoses(
        medications: [Medication],
        intakes: [MedicationIntake],
        withoutReminders: Bool = false,
        now: Date,
        calendar: Calendar
    ) -> [NextDose] {
        let span = now.addingTimeInterval(-overdueReach) ... now.addingTimeInterval(upcomingHorizon)
        var doses: [NextDose] = []
        for medication in medications
            where medication.countsAsActive && medication.notificationsEnabled != withoutReminders && medication.offersIntakeActions
        {
            let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: calendar.timeZone, now: now)
            for entry in medication.schedule.entries {
                for occurrence in slots(of: entry, in: span, context: context)
                    where MedicationLiveActivityPlan.isOwed(fire: occurrence.at, medication: medication)
                    && !MedicationLiveActivityPlan.isResolved(
                        medicationId: medication.id,
                        scheduledFor: occurrence.at,
                        intakes: intakes,
                        calendar: calendar
                    )
                    && !doses.contains(where: { $0.medicationId == medication.id && $0.scheduledAt == occurrence.at })
                    && (occurrence.at > now || isKnownOpen(
                        occurrence.at, entry: entry, medication: medication, intakes: intakes, now: now, calendar: calendar
                    ))
                {
                    let takeableUntil = MedicationLiveActivityPlan.takeableUntil(
                        occurrence, entry: entry, medication: medication, intakes: intakes, context: context, calendar: calendar
                    )
                    guard now <= takeableUntil else { continue }
                    doses.append(NextDose(
                        medicationId: medication.id,
                        medicationName: medication.name,
                        doseText: medication.shownDose,
                        scheduledAt: occurrence.at,
                        openUntil: occurrence.graceUntil,
                        takeableUntil: takeableUntil
                    ))
                }
            }
        }
        // Stable for one minute: the medication earlier in the list goes first.
        return doses.enumerated()
            .sorted { ($0.element.scheduledAt, $0.offset) < ($1.element.scheduledAt, $1.offset) }
            .map(\.element)
    }

    /// The plan's slots, and the one the server names as next due where the
    /// phone's own rule for a sparse cadence may see another.
    private static func slots(
        of entry: ScheduleEntry, in span: ClosedRange<Date>, context: MedicationRecurrenceEngine.Context
    ) -> [MedicationRecurrenceEngine.Occurrence] {
        let planned = MedicationRecurrenceEngine.occurrences(in: span, entry: entry, context: context)
        guard let due = context.serverNextDueAt, span.contains(due),
              !planned.contains(where: { abs($0.at.timeIntervalSince(due)) < 60 }),
              let named = MedicationRecurrenceEngine.nextOccurrence(after: due.addingTimeInterval(-1), entry: entry, context: context),
              named.at == due else { return planned }
        return planned + [named]
    }

    /// Whether a dose past its time is known to be open. Today's rows vouch
    /// for the last hours. For an older one the server has to say so, or its
    /// row does: a take of two days ago this phone never heard of would come
    /// back as "overdue", with a button to take it again.
    private static func isKnownOpen(
        _ slot: Date, entry: ScheduleEntry, medication: Medication, intakes: [MedicationIntake], now: Date, calendar: Calendar
    ) -> Bool {
        if medication.isServerFlaggedOverdueSlot(slot) { return true }
        let hasOpenRow = intakes.contains {
            $0.medicationId == medication.id && $0.status != .taken && $0.status != .skipped
                && calendar.isDate($0.doseState?.slotInstant ?? $0.scheduledAt, equalTo: slot, toGranularity: .minute)
        }
        if hasOpenRow { return true }
        // The server's next due date has moved on: this one is settled.
        if let due = medication.nextDueAt, due > slot.addingTimeInterval(60),
           MedicationRecurrenceEngine.isSingleSlotCadence(entry.cadence, oneShot: medication.oneShot) { return false }
        return now.timeIntervalSince(slot) <= MedicationLiveActivityPlan.overdueGrace + MedicationLiveActivityPlan.leadWindow
    }

    /// M11 — the dose the next-dose widget names at `date`, without those a
    /// tap took care of (`settled`):
    ///
    /// 1. the soonest one that is due then (``NextDose/isDue(at:)``),
    /// 2. else the latest one that is overdue and can still be taken,
    /// 3. else none. What is said then, "Nothing due" or "Still open", is up to
    ///    ``doseMoment(at:now:ledger:tap:calendar:)``.
    ///
    /// ``nextDose`` was due when the snapshot was written and gets no other
    /// rule: a missed morning dose kept the widget from every later one.
    func surfacedDose(at date: Date, settled: (NextDose) -> Bool = { _ in false }) -> NextDose? {
        // #368: with the others that were due when this was written.
        let doses = [nextDose].compactMap(\.self) + (doseDetail?.open ?? []) + upcomingDoses
        return Self.surfacedDose(among: doses.filter { !settled($0) }, at: date)
    }

    /// M11 — the moments after `now` at which
    /// ``doseMoment(at:now:ledger:tap:calendar:)`` can say something else: for
    /// every dose, with and without reminders, when it is named first, when
    /// it is due, after its deadline, when it can no longer be taken and when
    /// it no longer counts past midnight, and the end of trust in this
    /// snapshot.
    func upcomingFrameDates(after now: Date) -> [Date] {
        let dates = knownDoses.flatMap { dose in
            [
                dose.scheduledAt.addingTimeInterval(-MedicationLiveActivityPlan.leadWindow), dose.scheduledAt,
                dose.surfaceDeadline.addingTimeInterval(1), dose.takeableUntil?.addingTimeInterval(1),
                dose.countsPastMidnightUntil.addingTimeInterval(1)
            ].compactMap(\.self)
        } + [generatedAt.addingTimeInterval(WidgetTimelinePolicy.nextDoseStaleThreshold + 1)]
        return Array(Set(dates.filter { $0 > now })).sorted()
    }
}

extension WidgetSnapshot {
    /// `doses`, soonest first, within ``upcomingLimit`` on each side of `now`.
    static func bounded(_ doses: [NextDose], at now: Date) -> [NextDose] {
        Array(doses.filter { $0.scheduledAt <= now }.suffix(upcomingLimit) + doses.filter { $0.scheduledAt > now }.prefix(upcomingLimit))
    }

    /// The rule itself. The first of two doses at one time wins.
    static func surfacedDose(among doses: [NextDose], at date: Date) -> NextDose? {
        let due = doses.filter { $0.isDue(at: date) }
        if let first = due.map(\.scheduledAt).min() { return due.first { $0.scheduledAt == first } }
        let overdue = doses.filter { $0.isOverdue(at: date) }
        let last = overdue.map(\.scheduledAt).max()
        return overdue.first { $0.scheduledAt == last }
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
    static func make(from score: HealthScore?, asOf: Date) -> WidgetSnapshot.HealthScoreGlance? {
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
