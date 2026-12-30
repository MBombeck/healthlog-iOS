import SwiftUI

// MARK: - ROUTE-07 (v1.37.20) — skip and snooze

//
// Extracted from `VorsorgeReminderDetailSheet.swift` on 2026-08-23 (Plan 17-02,
// G2) so the SAME implementation can be mounted twice: once in the detail sheet
// where it has lived since 08-18, and once on the reminder tile, which is where
// the operator expects to reach it.
//
// It is one type rather than two, deliberately. The medication tile marks a dose
// taken or skipped without opening anything, and „Skip/Snooze funktionieren
// ordentlich" was read as sheet-only for exactly the reason the G2 button drift
// happened: a second copy is a second thing to forget. Both placements call the
// same store methods, reuse the same learned 404-refusal gate, and stamp nothing
// locally; only the button chrome differs, because a tile action and a sheet's
// full-width action are two different roles under R9.

/// The two accepted cycle actions, offered only where the server allows them.
///
/// **The capability gate is learned, not computed.** The accepted DTO publishes
/// nothing that identifies the one reminder family that refuses these routes —
/// appointment (encounter) reminders, which `404` on skip, snooze and history
/// alike — so a locally-derived gate would be a capability iOS invented. The
/// store offers the affordance until the server refuses it and then withdraws
/// it for that reminder, which is the only honest gate the contract exposes.
///
/// Nothing is stamped locally: the restarted interval, `lastSkippedAt`,
/// `skipCount`, the cleared snooze and the resolved `snoozedUntil` all arrive on
/// the canonical row. While a call is in flight the buttons disable and the row
/// above keeps saying exactly what it said before.
struct VorsorgeReminderLedgerActions: View {
    /// Where the pair is mounted. Both placements call the SAME store methods
    /// and reuse the SAME 404-refusal path; only the button shape differs,
    /// because a tile action and a sheet's full-width action are two different
    /// roles under R9 (and R9/E2-A1 for the tile one).
    enum Placement {
        /// Inside a reminder tile — quiet `HLTileActions` pair.
        case tile
        /// Inside the detail sheet — the pre-existing full-width `.secondary`.
        case sheet
    }

    let row: MeasurementReminderRow
    let store: MeasurementRemindersStore
    var placement: Placement = .sheet

    @State private var isPickingSnoozeDay = false
    @State private var snoozeDay = CalendarDay().adding(.day, 1)

    private var isBusy: Bool {
        store.pendingAction[row.id] != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            // The medication card's twin, so the same row: equal halves
            // while the longer label fits, stacked when it would break.
            switch placement {
            case .tile:
                HLTileActions(tileItems, subject: VorsorgeCard.title(for: row))
                    .disabled(isBusy)
            case .sheet:
                HLTileActionRow(spacing: HLSpace.sm) {
                    if store.supports(.skip, id: row.id) { skipButton }
                    if store.supports(.snooze, id: row.id) { snoozeButton }
                }
            }
            if isPickingSnoozeDay, store.supports(.snooze, id: row.id) { snoozePicker }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The tile's pair, as the medication card's: only what the server
    /// still allows for this reminder.
    private var tileItems: [HLTileAction.Item] {
        var items: [HLTileAction.Item] = []
        if store.supports(.skip, id: row.id) {
            items.append(HLTileAction.Item(
                "vorsorge.card.action.skip",
                icon: "forward.end",
                identifier: "vorsorge.card.action.skip"
            ) { Task { await store.skip(id: row.id) } })
        }
        if store.supports(.snooze, id: row.id) {
            items.append(HLTileAction.Item(
                "vorsorge.card.action.snooze",
                icon: "clock.badge",
                identifier: "vorsorge.card.action.snooze"
            ) { isPickingSnoozeDay.toggle() })
        }
        return items
    }

    private var skipButton: some View {
        HLButton("vorsorge.action.skip", systemImage: "forward.end", variant: .secondary) {
            Task { await store.skip(id: row.id) }
        }
        .disabled(isBusy)
        .accessibilityIdentifier("vorsorge.detail.skip")
    }

    private var snoozeButton: some View {
        HLButton("vorsorge.action.snooze", systemImage: "clock.badge", variant: .secondary) {
            isPickingSnoozeDay.toggle()
        }
        .disabled(isBusy)
        .accessibilityIdentifier("vorsorge.detail.snooze")
    }

    /// The day picker plus its confirm. The **range** is the published bound
    /// (at least tomorrow, at most five years out) because a picker must have
    /// one; the **value** is never clamped on the way out — an out-of-bounds day
    /// is the server's `422`, and rewriting it here would hide a refusal the
    /// contract deliberately put on the server.
    private var snoozePicker: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            HLDatePicker(day: $snoozeDay, in: Self.selectableRange()) {
                HLRowTitle("vorsorge.action.snooze.day")
            }
            .datePickerStyle(.compact)
            .accessibilityIdentifier("vorsorge.detail.snooze.day")
            snoozeConfirmButton {
                isPickingSnoozeDay = false
                // The wire field is `format: date`: the picked day as it is.
                let day = snoozeDay.key
                Task { await store.snooze(id: row.id, until: day) }
            }
        }
    }

    /// The confirm: one action on its own, so the secondary button in both
    /// placements; only the identifier tells them apart.
    private func snoozeConfirmButton(action: @escaping () -> Void) -> some View {
        HLButton("vorsorge.action.snooze.confirm", variant: .secondary, action: action)
            .disabled(isBusy)
            .accessibilityIdentifier(placement == .tile ? "vorsorge.card.action.snooze.confirm" : "vorsorge.detail.snooze.confirm")
    }

    /// The published window: at least tomorrow, at most five years out. Picker
    /// geometry, not due-date arithmetic.
    private static func selectableRange() -> ClosedRange<CalendarDay> {
        let first = CalendarDay().adding(.day, 1)
        return first ... first.adding(.year, 5)
    }
}
