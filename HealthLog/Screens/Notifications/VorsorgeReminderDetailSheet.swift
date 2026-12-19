import SwiftUI

/// **The bottom-to-top detail sheet a Vorsorge card
/// opens on tap.**
///
/// Its anatomy mirrored the former wellbeing start sheet, which gave way to
/// the start page in front of a check-in (13 Dec 2026): a sheet scaffold +
/// `ScrollView`, the Next/Last block on
/// top, the primary action (the SAME `VorsorgeCard.primaryAction` branch as the
/// card), then the shared ``HistoryLineChart`` of the linked metric's readings
/// with the recent "date · value" rows below. Presented at the scaffold's
/// `.standard` size → rises bottom-to-top and expands medium →
/// large on swipe, exactly like the mental-health card the operator loves.
///
/// Three arms (``VorsorgeCard/detailArm(for:)``):
/// - **metric** — the linked metric's reading history + recent "date · value" rows.
/// - **screening** — a "check-in" action, the severity-band chart ("score ·
///   band" annotation, same `mentalHealth.band.*` keys) behind a "Verlauf" row
///   so no score stands beside the start (#211), and a reference row into
///   the mental-health surface. The crisis / item-9 UI is NOT duplicated here.
/// - **free-text** — no chart: Next/Last + location (if set) + mark-done.
struct VorsorgeReminderDetailSheet: View {
    /// The standard sheet size, the one the wellbeing detail opened at too.
    static let size = HLSheetSize.standard
    /// It slides up, closes by a swipe and holds nothing typed: no cross
    /// (Alex, 29 Nov 2026; `docs/ui-standards.md` section 23).
    static let showsCloseButton = false

    let row: MeasurementReminderRow
    /// The shared store, passed **explicitly** rather than
    /// read from the environment. `row` is the snapshot `.sheet(item:)` captured,
    /// and a skip or a snooze replaces it with the server's canonical row, which
    /// only the store has. An `@Environment` lookup would have made the whole
    /// action-and-ledger surface disappear silently if it ever failed to inherit;
    /// a required parameter makes that a compile error instead.
    let store: MeasurementRemindersStore
    /// Measure-now — closes the sheet and opens the prefilled capture sheet.
    let onMeasure: (MetricKind) -> Void
    /// A screening reminder starts the mental-health check-in.
    let onCheckIn: () -> Void
    /// Free-text / scale-only — mark the reminder done server-side.
    let onMarkDone: () -> Void

    @Environment(\.appContainer) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var model: VorsorgeDetailModel?

    private var units: UnitPreferences {
        container?.settingsStore.unitPreferences ?? .standard
    }

    private var primaryAction: VorsorgeCard.PrimaryAction {
        VorsorgeCard.primaryAction(for: row)
    }

    /// The reminder as the store currently holds it — i.e. the last canonical
    /// row the server sent — falling back to the presented snapshot while the
    /// list has not been re-read. Everything the sheet renders reads this, so a
    /// completed skip is visible without re-opening the sheet.
    private var currentRow: MeasurementReminderRow {
        store.reminders.first { $0.id == row.id } ?? row
    }

    var body: some View {
        // The title is the reminder's own label, shown as it is.
        HLSheetScaffold(
            verbatim: headerTitle,
            size: Self.size,
            action: .done(),
            showsCloseButton: Self.showsCloseButton
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                    nextLastBlock
                    primaryButton
                    VorsorgeReminderLedgerActions(row: currentRow, store: store)
                    if let model {
                        detailBody(model: model)
                    }
                    VorsorgeReminderLedgerSection(row: currentRow, store: store)
                        // Loads here, not inside the section: the section is
                        // absent while the ledger is empty.
                        .task { await store.loadHistory(id: row.id) }
                }
                .padding(HLLayout.cardInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task { await onAppear() }
        }
    }

    // MARK: - Header / Next-Last

    private var headerTitle: String {
        if let resolved = VorsorgeCard.resolvedLabel(for: row) { return resolved }
        return MeasurementReminderType.label(for: row.measurementType, fallback: "")
    }

    private var nextLastBlock: some View {
        HLFactGroup {
            detailRow(
                label: String(localized: "vorsorge.card.nextDue"),
                value: VorsorgeCard.dueDisplayText(nextDueAt: currentRow.nextDueAt)
            )
            detailRow(
                label: String(localized: "vorsorge.card.lastDone"),
                value: VorsorgeCard.lastDoneDisplayText(lastSatisfiedAt: currentRow.lastSatisfiedAt)
            )
            // Both are server instants formatted, never computed. The
            // snooze row appears only while the cursor is still ahead of the
            // clock, which is the comparison the accepted DTO prescribes.
            if let until = currentRow.snoozedUntil, VorsorgeCard.isSnoozed(currentRow) {
                detailRow(
                    label: String(localized: "vorsorge.card.snoozed"),
                    value: HLDateFormat.date(until, style: .abbreviated)
                )
            }
            if currentRow.skipCount > 0 {
                detailRow(
                    label: String(localized: "vorsorge.card.skipped"),
                    value: String(
                        format: String(localized: "vorsorge.card.skipCount"),
                        currentRow.skipCount
                    )
                )
            }
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HLFactRow(label: Text(verbatim: label), value: Text(verbatim: value))
    }

    // MARK: - Primary action (same branch as the card)

    @ViewBuilder
    private var primaryButton: some View {
        switch primaryAction {
        case let .measure(kind):
            HLButton("vorsorge.card.measureNow", systemImage: "plus", variant: .secondary) {
                dismiss()
                onMeasure(kind)
            }
            .accessibilityIdentifier("vorsorge.detail.measureNow")
        case .checkIn:
            HLButton("vorsorge.card.checkIn", systemImage: "brain.head.profile", variant: .secondary) {
                dismiss()
                onCheckIn()
            }
            .accessibilityIdentifier("vorsorge.detail.checkIn")
        case .markDone:
            HLButton("vorsorge.card.markDone", systemImage: "checkmark", variant: .secondary) {
                onMarkDone()
                dismiss()
            }
            .accessibilityIdentifier("vorsorge.detail.markDone")
        }
    }

    // MARK: - Detail body (chart + rows / empty / loading)

    @ViewBuilder
    private func detailBody(model: VorsorgeDetailModel) -> some View {
        switch model.arm {
        case .freeText:
            freeTextBody
        case .metric:
            metricBody(model: model)
        case let .screening(instrument):
            screeningBody(model: model, instrument: instrument)
        }
    }

    // MARK: - Metric arm

    /// Under two readings there is no chart and no "history appears
    /// later" block with a retry; a single reading still shows in the list.
    @ViewBuilder
    private func metricBody(model: VorsorgeDetailModel) -> some View {
        if model.isLoading, model.points.isEmpty {
            loadingState
        } else {
            if !model.points.isEmpty {
                chart(model: model, bandByID: [:])
            }
            recentReadings(model: model)
        }
    }

    // MARK: - Screening arm

    /// The sheet carries the check-in's start, so the screener's scores and
    /// bands do not stand in it: seeing the last result right before answering
    /// pulls the new answers toward it (#211, web 1.50). The trend is one
    /// deliberate step further, behind "Verlauf".
    @ViewBuilder
    private func screeningBody(model: VorsorgeDetailModel, instrument: MentalHealthInstrument) -> some View {
        if !model.points.isEmpty {
            HLCard(layout: .rows) {
                NavigationLink {
                    HLPage {
                        chart(model: model, bandByID: bandByID(model: model, instrument: instrument))
                    }
                    .navigationTitle(Text("vorsorge.detail.history"))
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    HLRow("vorsorge.detail.history", accessory: .chevron)
                }
                .buttonStyle(.hlRow)
                .accessibilityIdentifier("vorsorge.detail.screening.history")
            }
        }
        // The crisis / item-9 UI is NOT duplicated here — it stays owned by the
        // mental-health surface. We only point the way there.
        screeningReferenceRow
    }

    /// The way to the check-in is a row of this reminder, not a menu entry:
    /// the whole row is the button, without a chevron.
    private var screeningReferenceRow: some View {
        HLRowButton(action: onCheckIn) {
            HLRow("vorsorge.detail.screening.reference")
        }
        .accessibilityIdentifier("vorsorge.detail.screening.reference")
    }

    /// `[assessment id: localized band label]` for the screening chart's
    /// "score · band" annotation — the SAME `mentalHealth.band.*` keys as the
    /// mental-health card.
    private func bandByID(model: VorsorgeDetailModel, instrument: MentalHealthInstrument) -> [String: String] {
        Dictionary(
            model.screeningRows.map { row in
                (row.id, NSLocalizedString(
                    "mentalHealth.band.\(instrument.rawValue).\(row.severityBand)",
                    comment: "Mental-health severity band label"
                ))
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    // MARK: - Free-text arm

    /// The location when there is one; a free-text reminder needs no
    /// line saying it has no linked measurement.
    @ViewBuilder
    private var freeTextBody: some View {
        if let location = row.location, !location.isEmpty {
            detailRow(label: String(localized: "reminders.create.location.label"), value: location)
        }
    }

    // MARK: - Chart

    private func chart(model: VorsorgeDetailModel, bandByID: [String: String]) -> some View {
        // A metric arm plots in the account's unit (the axis shows
        // the numbers). The annotation still formats the CANONICAL point,
        // looked up by id, because `chartValueText` converts it itself.
        let canonicalByID = Dictionary(model.points.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let plotted: [HistoryLineChart.Point] = if case let .metric(kind) = model.arm {
            model.points.map { .init(id: $0.id, date: $0.date, value: units.displayValue($0.value, kind: kind)) }
        } else {
            model.points
        }
        return HistoryLineChart(
            title: "vorsorge.detail.history",
            points: plotted,
            yDomain: model.yDomain,
            xValueLabel: String(localized: "vorsorge.detail.axis.date"),
            yValueLabel: String(localized: "vorsorge.detail.axis.value"),
            annotation: { point in chartValueText(canonicalByID[point.id] ?? point, model: model, bandByID: bandByID) },
            accessibilityDescription: { point in
                let canonical = canonicalByID[point.id] ?? point
                return "\(HLDateFormat.date(point.date, style: .abbreviated)): \(chartValueText(canonical, model: model, bandByID: bandByID))"
            }
        )
    }

    /// Formatted point value: a metric's unit-aware value, or a screener's
    /// "score · band".
    private func chartValueText(
        _ point: HistoryLineChart.Point,
        model: VorsorgeDetailModel,
        bandByID: [String: String]
    ) -> String {
        switch model.arm {
        case let .metric(kind):
            return MetricValueFormatter.formatScalar(point.value, kind: kind, units: units)
        case .screening:
            let band = bandByID[point.id] ?? ""
            return band.isEmpty ? "\(Int(point.value))" : "\(Int(point.value)) (\(band))"
        case .freeText:
            return "\(Int(point.value))"
        }
    }

    private var loadingState: some View {
        ProgressView()
            .frame(maxWidth: .infinity, minHeight: 180)
            .accessibilityLabel(Text("vorsorge.detail.history"))
    }

    @ViewBuilder
    private func recentReadings(model: VorsorgeDetailModel) -> some View {
        if !model.metricMeasurements.isEmpty {
            HLCard("vorsorge.detail.recent", layout: .rows) {
                ForEach(model.metricMeasurements.prefix(7).map { $0 }) { measurement in
                    HLHistoryRow(
                        date: Text(verbatim: HLDateFormat.date(measurement.recordedAt, style: .abbreviated)),
                        value: Text(verbatim: MetricValueFormatter.formattedValue(measurement, units: units))
                    )
                }
            }
        }
    }

    // MARK: - Lifecycle

    private func onAppear() async {
        if model == nil, let container {
            model = VorsorgeDetailModel(
                row: row,
                measurementsRepo: container.measurementsRepo,
                mentalHealthStore: container.mentalHealthStore
            )
        }
        await model?.load()
    }
}

// MARK: - ROUTE-07 (v1.37.20) — the completion ledger

/// The reminder's server completion ledger: one row per satisfy (from any path)
/// and per skip, newest first, exactly as `GET …/{id}/history` returned them.
///
/// **Nothing here is reconstructed.** The reminder row this section is handed
/// carries `lastSatisfiedAt`, `lastSkippedAt` and `skipCount`, and a surface
/// that wanted to look complete could assemble a plausible history out of them
/// without ever calling the route. `VorsorgeCard.ledgerState(_:)` takes the
/// ledger and *not* the row for exactly that reason, and the row is used here
/// only for its `id`.
///
/// The three ways a ledger can be absent stay three different states: not
/// asked yet (a spinner), honestly empty and not offered for this reminder at
/// all. The last two show no section rather than a sentence each.
private struct VorsorgeReminderLedgerSection: View {
    let row: MeasurementReminderRow
    let store: MeasurementRemindersStore

    private var state: VorsorgeCard.LedgerState {
        VorsorgeCard.ledgerState(store.ledger(for: row.id))
    }

    /// An empty ledger and one not offered for this reminder show no
    /// section: no heading over a sentence about app versions. The host starts
    /// the load (`.task` at the call site), because an absent section cannot.
    var body: some View {
        switch state {
        case .empty, .unsupported:
            EmptyView()
        default:
            HLCard("vorsorge.history.title") {
                content
            }
            .accessibilityIdentifier("vorsorge.detail.history")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 60)
                .accessibilityLabel(Text("vorsorge.history.title"))
        case .unsupported, .empty:
            EmptyView()
        case let .loaded(entries, hasMore):
            entryList(entries)
            if hasMore { loadMoreButton }
        case let .failed(entries, hasMore):
            entryList(entries)
            note("vorsorge.history.failed")
            retryButton(hasMore: hasMore)
        }
    }

    private func entryList(_ entries: [VorsorgeCard.LedgerEntry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                entryRow(entry)
            }
        }
    }

    /// One ledger row: the kind with its date at the right, provenance and
    /// the server-derived punctuality in one line under it. An unrecognised
    /// `kind`/`source` renders its neutral label **and** the raw token the
    /// server sent, because a silently dropped row is a hole in a history
    /// nobody can otherwise see.
    private func entryRow(_ entry: VorsorgeCard.LedgerEntry) -> some View {
        var row = HLRow(
            title: Text(LocalizedStringKey(entry.kindKey)),
            detail: HLRowDetail.text([
                NSLocalizedString(entry.sourceKey, comment: "Vorsorge ledger entry source"),
                NSLocalizedString(entry.punctualityKey, comment: "Vorsorge ledger entry punctuality"),
                entry.unknownWireValue
            ]),
            value: Text(verbatim: HLDateFormat.date(entry.occurredAt, style: .abbreviated))
        )
        row.valueEmphasis = .setting
        return row
            .accessibilityElement(children: .combine)
    }

    /// The page's one way to the next entries: the link under the list, the
    /// small progress in its place while they load.
    private var loadMoreButton: some View {
        HLLoadMoreRow(hasMore: true, isLoading: store.ledger(for: row.id).isLoading) {
            Task { await store.loadHistory(id: row.id) }
        }
    }

    private func retryButton(hasMore: Bool) -> some View {
        HLButton("vorsorge.history.retry", variant: .secondary) {
            Task { await store.loadHistory(id: row.id, reset: !hasMore) }
        }
        .disabled(store.ledger(for: row.id).isLoading)
        .accessibilityIdentifier("vorsorge.detail.history.retry")
    }

    /// Plain caption, no decorative info glyph.
    private func note(_ key: LocalizedStringKey) -> some View {
        HLEmptyNote(key)
    }
}
