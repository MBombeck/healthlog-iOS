import SwiftUI

/// **v1.27.7 — the hero score-ring picker.**
///
/// Lets the user choose up to ``ScoreRingID/maxSelected`` scores from the closed
/// ``ScoreRingID`` set to feature as dashboard hero rings. On Save it hands the
/// chosen ids AND the hero ring order back to the caller, which persists both
/// via ``DashboardLayoutStore/setScoreRings(selected:heroOrder:)`` (the widgets
/// PUT with the preserve-when-absent contract). The server RESOLVES today's
/// value per ring; this sheet only records the choice.
///
/// **The order section is gone.** Parity Build 4 · 4.8 added a
/// move-up/move-down list over ``HeroRingID`` for the hero row on the
/// dashboard. That row no longer exists anywhere: iOS moved the rings to
/// Insights (`acb44cb70`), and the web hero dropped its ring cluster in
/// v1.29.1. Insights orders its cards by the pick sequence, so the editor
/// changed nothing the user could see, and its copy („Reihenfolge auf der
/// Startseite") described a place the rings had left. The stored
/// `heroRingOrder` is still reconciled against the selection on every toggle
/// and saved with it, so the server value stays consistent.
///
/// The server has preserved `heroRingOrder` when a payload omits it since
/// v1.27.27 (`api/dashboard/widgets/route.ts:286-310`).
///
/// **Server 1.51 (#232): the rings of Home's score row.** With
/// ``ServerFeatureKey/dashboardHeroRings`` the same sheet edits which rings
/// the row on Home shows and in what order (``HeroRingsEdit``): the chosen
/// rings first, in their order, each a switch and a handle to drag; the other
/// rings the server offers below, switched off. Three by default, any number
/// by hand, at least one. Without the key the sheet is exactly as before.
struct ScoreRingSelectionSheet: View {
    /// The current selection to pre-check the rows (selection-ordered).
    let initialSelection: [ScoreRingID]
    /// The current hero ring order (anchor + selection), reconciled by the
    /// caller. Empty → derived from `initialSelection` on the fly.
    var initialOrder: [HeroRingID] = []
    /// Server 1.51: the score row's rings to edit instead; `nil` without
    /// ``ServerFeatureKey/dashboardHeroRings``.
    var heroRings: HeroRingsEdit?
    /// Called with the new selection + hero order when the user saves.
    let onSave: ([ScoreRingID], [HeroRingID]) -> Void

    /// Working selection — ORDERED (append-on-select): the pick sequence is the
    /// order the Insights cards render in.
    @State private var selection: [ScoreRingID]
    /// Stored hero order, no longer editable here. Kept reconciled against
    /// `selection` on every toggle so a deselected ring never lingers in it.
    @State private var order: [HeroRingID]

    init(
        initialSelection: [ScoreRingID],
        initialOrder: [HeroRingID] = [],
        heroRings: HeroRingsEdit? = nil,
        onSave: @escaping ([ScoreRingID], [HeroRingID]) -> Void
    ) {
        self.initialSelection = initialSelection
        self.initialOrder = initialOrder
        self.heroRings = heroRings
        self.onSave = onSave
        _selection = State(initialValue: initialSelection)
        _order = State(initialValue: HeroRingID.resolved(
            order: initialOrder.isEmpty ? nil : initialOrder,
            selected: initialSelection
        ))
    }

    private var isAtCap: Bool {
        selection.count >= ScoreRingID.maxSelected
    }

    var body: some View {
        if let heroRings {
            HeroRingsEditor(edit: heroRings)
        } else {
            capped
        }
    }

    /// The picker before server 1.51: up to three score rings for Insights.
    private var capped: some View {
        HLSheetScaffold(
            "Score rings",
            size: .standard,
            action: .save {
                onSave(selection, order)
                return true
            },
            isDirty: selection != initialSelection
        ) {
            HLPage {
                Text(String(
                    localized: "Pick up to \(ScoreRingID.maxSelected) scores to feature in Insights.",
                    comment: "Score-ring picker subtitle"
                ))
                .hlText(.factLabel)
                .fixedSize(horizontal: false, vertical: true)

                HLCard(layout: .rows) {
                    ForEach(ScoreRingID.allCases, id: \.self) { id in
                        row(for: id)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(for id: ScoreRingID) -> some View {
        let isSelected = selection.contains(id)
        // A non-selected row is disabled once the cap is reached — the user
        // must deselect one first (honest cap, no silent drop).
        let isDisabled = !isSelected && isAtCap
        // Several scores at once: the circle at the leading edge (M3).
        HLChoiceRow(
            title: Text(id.label),
            detail: Text(description(for: id)),
            isSelected: isSelected,
            mode: .multiple
        ) {
            toggle(id)
        }
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1)
        .accessibilityHint(Text(isDisabled
                ? String(localized: "Deselect a score first")
                : String(localized: "Double-tap to toggle")))
    }

    private func toggle(_ id: ScoreRingID) {
        if let idx = selection.firstIndex(of: id) {
            selection.remove(at: idx)
        } else if selection.count < ScoreRingID.maxSelected {
            selection.append(id)
        }
        // Keep the order reconciled against the live selection: a ring the user
        // just dropped must leave the order in the same gesture, and a newly
        // picked one appears at the tail (never silently at the front).
        order = HeroRingID.resolved(order: order, selected: selection)
    }

    /// A one-line "what needs what" description per ring so the user knows why a
    /// ring might not resolve (a wearable-derived score vs the always-available
    /// medication tally).
    private func description(for id: ScoreRingID) -> String {
        switch id {
        case .readiness:
            String(localized: "Your daily readiness blend.", comment: "READINESS ring picker description")
        case .recovery:
            String(localized: "Overnight recovery from your wearable.", comment: "RECOVERY ring picker description")
        case .sleepScore:
            String(localized: "Last night's sleep quality.", comment: "SLEEP_SCORE ring picker description")
        case .medCompliance:
            String(localized: "Today's medication doses taken.", comment: "MED_COMPLIANCE ring picker description")
        }
    }
}

// MARK: - Server 1.51: the rings of Home's score row

/// What the sheet edits with ``ServerFeatureKey/dashboardHeroRings``: the
/// chosen rings, the rings on offer, and how a choice is saved.
struct HeroRingsEdit {
    let chosen: [HeroRingID]
    let offered: [HeroRingID]
    let onSave: ([HeroRingID]) -> Void

    /// The edit for the current account, or `nil` without the key (the sheet
    /// is then the capped picker). The pre-fill is the server's resolved
    /// choice and offer from the morning read where it has them; a save
    /// writes the layout and reads the morning again, so the row on Home
    /// draws what the server resolved.
    @MainActor
    static func current(
        layoutStore: DashboardLayoutStore,
        digestStore: DailyDigestStore?,
        featureKeys: String? = ServerFeatureKeys.storedValue()
    ) -> HeroRingsEdit? {
        guard HeroRingChoice.isOpen(featureKeys: featureKeys) else { return nil }
        let resolved = digestStore?.morning?.heroRings
        let chosen = HeroRingChoice.chosen(resolved: resolved?.chosenRings, storedOrder: layoutStore.storedHeroRingOrder)
        return HeroRingsEdit(
            chosen: chosen,
            offered: HeroRingChoice.offered(choices: resolved?.choiceRings, chosen: chosen)
        ) { next in
            Task {
                await layoutStore.setHeroRings(next)
                await digestStore?.refresh()
            }
        }
    }
}

/// The chosen rings in their order with a handle to drag, then the rings
/// left out. The same rows as the Insights arrangement (a switch per row,
/// the list in edit mode from the start), so both read alike.
private struct HeroRingsEditor: View {
    let edit: HeroRingsEdit
    @State private var chosen: [HeroRingID]

    init(edit: HeroRingsEdit) {
        self.edit = edit
        _chosen = State(initialValue: edit.chosen)
    }

    private var maximum: Int {
        HeroRingChoice.maximum(heroRingsOpen: true, offered: edit.offered)
    }

    private var leftOut: [HeroRingID] {
        edit.offered.filter { !chosen.contains($0) }
    }

    var body: some View {
        HLSheetScaffold(
            "Score rings",
            size: .standard,
            action: .save {
                edit.onSave(chosen)
                return true
            },
            isDirty: chosen != edit.chosen
        ) {
            List {
                Section {
                    ForEach(chosen, id: \.self) { ring in
                        row(ring)
                    }
                    .onMove { chosen.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    HLSectionHeader("settings.dashboard.heroRings.onHome")
                }
                .hlFormRowSurface()
                if !leftOut.isEmpty {
                    Section {
                        ForEach(leftOut, id: \.self) { ring in
                            row(ring)
                                .moveDisabled(true)
                        }
                    } header: {
                        HLSectionHeader("Hidden")
                    }
                    .hlFormRowSurface()
                }
            }
            .listStyle(.insetGrouped)
            .hlPageMargins()
            .hlScrollEdgeSoft()
            // The sheet exists to choose and order: the handles show at once.
            .environment(\.editMode, .constant(.active))
            .accessibilityIdentifier("settings.dashboard.heroRings.list")
        }
    }

    private func row(_ ring: HeroRingID) -> some View {
        HLSettingsToggleRow(
            title: Self.title(ring),
            description: nil,
            isOn: Binding(
                get: { chosen.contains(ring) },
                set: { _ in chosen = HeroRingChoice.toggling(ring, in: chosen, maximum: maximum) }
            ),
            // The last ring stays: the row always shows at least one.
            isEnabled: !(chosen.contains(ring) && chosen.count == 1),
            accessibilityID: "settings.dashboard.heroRings.\(ring.rawValue)"
        )
    }

    /// The catalog key of each ring's name, the same names as
    /// ``HeroRingID/label``.
    private static func title(_ ring: HeroRingID) -> LocalizedStringKey {
        switch ring {
        case .healthScore: "Health score"
        case .sleepScore: "Sleep score"
        case .readiness: "Readiness"
        case .recovery: "Recovery"
        case .medCompliance: "Medication"
        case .cycle: "Cycle"
        }
    }
}
