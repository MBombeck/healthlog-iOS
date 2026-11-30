#if canImport(ActivityKit)
    import ActivityKit
    import SwiftUI
    import WidgetKit

    // MARK: - Settled elsewhere / unverified (K7)

    /// The slot is settled in the shared ledger (taken or skipped on another
    /// device, the web, a notification): a quiet mark, no clock.
    struct ResolvedGlyph: View {
        let taken: Bool

        var body: some View {
            Image(systemName: taken ? "checkmark.circle.fill" : "forward.end.circle")
                .foregroundStyle(taken ? LAColor.success : LAColor.textSecondary)
                .accessibilityLabel(ResolvedLabel.key(taken: taken))
        }
    }

    /// "Taken" / "Skipped" without a time: the ledger vouches for the slot,
    /// the Activity's own state does not know when.
    struct ResolvedLabel: View {
        let taken: Bool

        static func key(taken: Bool) -> LocalizedStringKey {
            taken ? LAStrings.takenConfirmation : "la.relay.status.skipped"
        }

        var body: some View {
            Label(Self.key(taken: taken), systemImage: taken ? "checkmark.circle.fill" : "forward.end.circle")
                .font(.title3.weight(.semibold))
                .foregroundStyle(taken ? LAColor.success : LAColor.textSecondary)
        }
    }

    /// The state can no longer vouch for the dose: neutral, nothing counts.
    struct UnverifiedGlyph: View {
        var body: some View {
            Image(systemName: "exclamationmark.arrow.circlepath")
                .foregroundStyle(LAColor.textSecondary)
                .accessibilityLabel(LAStrings.checkStatus)
        }
    }

    struct UnverifiedLabel: View {
        var body: some View {
            Label(LAStrings.checkStatus, systemImage: "exclamationmark.arrow.circlepath")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(LAColor.textSecondary)
        }
    }

    extension ActivityViewContext<MedicationActivityAttributes> {
        /// The one decision every region renders, taken at each render against
        /// the App Group ledger (read only): a dose settled elsewhere shows as
        /// settled even when no update or end reached this Activity.
        var surface: MedicationActivityAttributes.ContentState.Surface {
            state.surface(
                now: .now,
                isStale: isStale,
                resolvedTaken: ResolvedDoseLedger().read().resolvedTaken(
                    medicationId: attributes.medicationId,
                    slotAt: attributes.intakeScheduledFor
                )
            )
        }
    }
#endif
