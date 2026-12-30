import SwiftUI

// The deep-link placeholder and first-paint skeleton of `MedicationsScreen`
// live here so the screen file stays under the 600-line budget. They are
// module-internal (used only by `MedicationsScreen`).

// MARK: - Deep-link placeholder

/// QoS-1 — the cold `healthlog://medications/<id>` placeholder shown
/// while the catalog hydrates before the requested medication can be resolved.
///
/// The pre-fix version was a bare `ProgressView` whose `.task` called
/// `store.load()` with **no error capture**, so an offline cold-start or a 5xx
/// left the user staring at an infinite spinner with no signal anything went
/// wrong. This view owns the load and renders three honest terminal states:
///
/// - **loading** — the calm spinner while the first load is in flight,
/// - **error** — the canonical `ErrorBanner` over the spinner with an "Erneut
///   versuchen" retry that re-drives `store.load(force:)`,
/// - **not found** — once the load settles (`!isLoading`, `error == nil`) but
///   the requested id is absent (a stale reminder for an archived/deleted med),
///   a calm empty state instead of a spinner that never resolves.
struct MedicationDeepLinkPlaceholder: View {
    let store: MedicationsStore
    let requestedID: String

    /// The load has settled with no error, the catalog is non-empty, and the
    /// requested medication still isn't present → terminal "not found".
    private var isNotFound: Bool {
        Self.isNotFound(
            isLoading: store.isLoading,
            hasError: store.error != nil,
            isCatalogEmpty: store.medications.isEmpty,
            isResolvable: store.medications.contains { $0.id == requestedID }
        )
    }

    /// Pure decision (A360-4 QoS-1): the placeholder shows the terminal
    /// "not found" state only once the load has settled (`!isLoading`), no error
    /// is up (an error owns the screen instead), the catalog actually loaded
    /// (non-empty), and the requested id is still absent. Extracted so the
    /// precedence is unit-testable without hosting the view. `nonisolated` —
    /// pure decision, no view state, so it needn't hop to the main actor.
    nonisolated static func isNotFound(
        isLoading: Bool,
        hasError: Bool,
        isCatalogEmpty: Bool,
        isResolvable: Bool
    ) -> Bool {
        !isLoading && !hasError && !isCatalogEmpty && !isResolvable
    }

    var body: some View {
        Group {
            if isNotFound {
                // The sentence keeps only what the title does not say.
                HLEmptyState(
                    icon: "pills.circle",
                    title: "Medication not found",
                    message: "medications.deeplink.notFound.reason"
                )
                .accessibilityIdentifier("medications.deeplink.notFound")
            } else {
                HLInlineProgress()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .hlScreenBackground()
        .hlErrorBannerOverlay(error: store.error) {
            Task { await store.load(force: true) }
        }
        .task { if store.medications.isEmpty { await store.load() } }
    }
}

// MARK: - First-paint skeleton

/// First-paint silhouette painted while the Medications tab cold-starts: the
/// section header and the medication cards in the grid they arrive in
/// (``ActiveMedicationsSection/grid(_:)``), so nothing moves when they land.
///
/// Gate: `isShowingInitialSkeleton` = `isLoading && medications.isEmpty &&
/// todayIntakes.isEmpty`.
struct MedicationsSkeletonContent: View {
    /// Four cards close their rows in one, two and three columns.
    nonisolated static let cardCount = 4

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: HLLayout.cardGap) {
            HLSkeleton(.capsule, width: 160, height: 18)
            ActiveMedicationsSection.grid(dynamicTypeSize).callAsFunction {
                ForEach(0 ..< Self.cardCount, id: \.self) { _ in
                    MedicationCardSkeleton()
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Loading medications"))
    }
}

/// The silhouette of a ``MedicationCard``: name, last and next intake, the
/// adherence bar, the two buttons.
private struct MedicationCardSkeleton: View {
    var body: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                HLSkeleton(.capsule, width: 140, height: 16)
                ForEach(0 ..< 2, id: \.self) { _ in
                    HStack(spacing: HLSpace.md) {
                        HLSkeleton(.capsule, width: 110, height: 14)
                        Spacer(minLength: 0)
                        HLSkeleton(.capsule, width: 80, height: 14)
                    }
                }
                HLSkeleton(.capsule, height: 8)
                HStack(spacing: HLSpace.sm) {
                    HLSkeleton(height: HLTileAction.tokens.minHeight, cornerRadius: HLRadius.md)
                    HLSkeleton(height: HLTileAction.tokens.minHeight, cornerRadius: HLRadius.md)
                }
            }
        }
    }
}
