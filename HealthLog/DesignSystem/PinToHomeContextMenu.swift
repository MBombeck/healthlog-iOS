import SwiftUI

/// v0.14 A — "pin to home" long-press affordance shared by the Insights
/// metric tiles and the Dashboard tiles.
///
/// Attaches a `.contextMenu` with a single toggle action:
/// - "Add to Home" when the metric is not on the dashboard tile-strip.
/// - "Remove from Home" when it is.
///
/// The action flips `tileVisible` on the server-backed
/// `DashboardWidgetLayout` via `DashboardLayoutStore.setPinned(forId:pinned:)`
/// (optimistic write-through; the same PUT path the customisation screen uses),
/// fires a light haptic, and surfaces a brief confirmation toast through the
/// app-wide `UndoCoordinator` (tap "Undo" to reverse the pin).
///
/// **Honest gating** — the menu action is only offered when the metric maps
/// to a real server widget id (`DashboardWidgetId.id(forMetricKind:)` is
/// non-nil). Metrics without an id (the v1.10 additive signals,
/// derived/composite tiles) can't be persisted server-side, so we omit the
/// action entirely rather than show a dead button.
struct PinToHomeContextMenu: ViewModifier {
    /// The layout row the action flips.
    let kind: MetricKind
    /// The kind the tile shows, for the toast's name. Differs from `kind` only
    /// in the Dashboard pulse slot when it shows resting heart rate.
    let shownKind: MetricKind
    /// Server 1.50, Home only: "Always in the row" keeps the tile in Home's
    /// one row (`widgets[].pinned`, the web's "Always in the row").
    var offersRowPin = false
    let container: AppContainer?

    /// The rows the action flips, the owning row first: `kind`'s, plus
    /// `shownKind`'s where the slot shows another series. With only the owning
    /// row hidden, the shown series would reappear in its own slot.
    static func widgetIds(kind: MetricKind, shownKind: MetricKind) -> [String] {
        guard let widgetId = DashboardWidgetId.id(forMetricKind: kind) else { return [] }
        guard shownKind != kind, let shownId = DashboardWidgetId.id(forMetricKind: shownKind) else { return [widgetId] }
        return [widgetId, shownId]
    }

    func body(content: Content) -> some View {
        let widgetIds = Self.widgetIds(kind: kind, shownKind: shownKind)
        if let container, !widgetIds.isEmpty {
            content.contextMenu {
                if offersRowPin, let owner = widgetIds.first {
                    RowPinToggle(widgetId: owner, layoutStore: container.dashboardLayoutStore)
                }
                PinToHomeButton(
                    kind: shownKind,
                    widgetIds: widgetIds,
                    layoutStore: container.dashboardLayoutStore,
                    undoCoordinator: container.undoCoordinator
                )
            }
        } else {
            content
        }
    }
}

/// The single toggle button inside the context menu. Split out so it can read
/// the live `isPinned` state from the `@Observable` layout store at render time
/// (the menu rebuilds when long-pressed, so the label always reflects truth).
private struct PinToHomeButton: View {
    let kind: MetricKind
    /// Owning row first; it decides the label.
    let widgetIds: [String]
    let layoutStore: DashboardLayoutStore
    let undoCoordinator: UndoCoordinator

    var body: some View {
        let pinned = widgetIds.first.map { layoutStore.isPinned(forId: $0) } ?? false
        Button {
            pin(!pinned)
        } label: {
            if pinned {
                Label {
                    Text("Remove from Home", comment: "Context-menu action — unpin a metric tile from the home dashboard")
                } icon: {
                    Image(systemName: "rectangle.badge.minus")
                }
            } else {
                Label {
                    Text("Add to Home", comment: "Context-menu action — pin a metric tile to the home dashboard")
                } icon: {
                    Image(systemName: "rectangle.badge.plus")
                }
            }
        }
    }

    private func pin(_ pinned: Bool) {
        let name = String(localized: kind.descriptor.title)
        let message = pinned
            ? String(
                localized: "\(name) added to Home",
                comment: "Toast — metric pinned to home dashboard. %@ = metric name."
            )
            : String(
                localized: "\(name) removed from Home",
                comment: "Toast — metric unpinned from home dashboard. %@ = metric name."
            )
        // Explicit capture: the undo closure below holds the store weakly;
        // Swift 6.4 (#ImplicitStrongCapture) wants the outer strong capture named.
        Task { @MainActor [layoutStore] in
            // Only confirm what was saved. On a failure the store has rolled
            // the tile back; a "done" toast with Undo would claim the opposite.
            guard await layoutStore.setPinned(forIds: widgetIds, pinned: pinned) else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            let ids = widgetIds
            undoCoordinator.enqueue(message: message) { [weak layoutStore] in
                await layoutStore?.setPinned(forIds: ids, pinned: !pinned)
            }
        }
    }
}

/// "Always in the row": a checkmark toggle that pins the tile to Home's one
/// row. The row reorders at once; the save follows and rolls back on error.
private struct RowPinToggle: View {
    let widgetId: String
    let layoutStore: DashboardLayoutStore

    var body: some View {
        Toggle(isOn: Binding(
            get: { layoutStore.isRowPinned(forId: widgetId) },
            set: { pinned in
                Task { @MainActor [layoutStore, widgetId] in
                    let saved = await layoutStore.setRowPinned(forId: widgetId, pinned: pinned)
                    UINotificationFeedbackGenerator().notificationOccurred(saved ? .success : .error)
                }
            }
        )) {
            Label {
                Text("Always in the row", comment: "Tile menu toggle: the tile always stands in Home's one row of tiles")
            } icon: {
                Image(systemName: "pin")
            }
        }
    }
}

extension View {
    /// Attaches the shared "pin to home" long-press menu for a metric tile.
    /// No-op (returns self) for metrics without a server widget id — see
    /// `PinToHomeContextMenu`.
    func pinToHomeContextMenu(
        kind: MetricKind,
        shownKind: MetricKind? = nil,
        offersRowPin: Bool = false,
        container: AppContainer?
    ) -> some View {
        modifier(PinToHomeContextMenu(
            kind: kind,
            shownKind: shownKind ?? kind,
            offersRowPin: offersRowPin,
            container: container
        ))
    }
}
