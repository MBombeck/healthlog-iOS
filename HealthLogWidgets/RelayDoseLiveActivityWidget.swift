import ActivityKit
import SwiftUI
import WidgetKit

/// **#190 — the Live Activity the push relay starts.**
///
/// Same look as ``MedicationLiveActivityWidget``: the title, the same clock in
/// the corner (``LADoseClock``), the state as a short caption. The title is the name the app
/// resolved from its own server for the started dose
/// (``RelayLiveActivityLabel``); the push and the attributes carry none, so
/// until the app has it the title stays neutral. A stale Activity asks to
/// check the status.
///
/// **Device test 23.11.** The name and the dose are those of exactly this
/// Activity (``RelayActivityLabels``, by `activityID`), and an Activity that
/// knows its dose has the same "Taken" button as the app's own.
struct RelayDoseLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HealthLogDoseAttributes.self) { context in
            RelayDoseLockScreenView(
                state: context.state, isStale: context.isStale,
                activityID: context.activityID, startId: context.attributes.s
            )
            .activityBackgroundTint(LAColor.surface)
            .activitySystemActionForegroundColor(LAColor.text)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "pills.fill")
                        .foregroundStyle(LAColor.accent)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    LADoseClock(clock: context.state.clock(isStale: context.isStale))
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(context.state.isOverdue ? LAColor.danger : LAColor.text)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(RelayDoseCopy.title(for: context.state, activityID: context.activityID, startId: context.attributes.s))
                            .font(.headline)
                            .foregroundStyle(LAColor.text)
                        Text(RelayDoseCopy.caption(context.state, isStale: context.isStale))
                            .font(.caption)
                            .foregroundStyle(LAColor.textSecondary)
                        RelayDoseTakenButton(state: context.state, activityID: context.activityID, startId: context.attributes.s)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: "pills.fill")
                    .foregroundStyle(LAColor.accent)
                    .accessibilityHidden(true)
            } compactTrailing: {
                LADoseClock(clock: context.state.clock(isStale: context.isStale))
                    .monospacedDigit()
                    .frame(maxWidth: 52)
                    .foregroundStyle(context.state.isOverdue ? LAColor.danger : LAColor.text)
            } minimal: {
                Image(systemName: context.state.confirmed || context.state.status == .taken ? "checkmark" : "pills.fill")
                    .foregroundStyle(LAColor.accent)
                    .accessibilityHidden(true)
            }
            .keylineTint(LAColor.accent)
        }
    }
}

private struct RelayDoseLockScreenView: View {
    let state: HealthLogDoseContentState
    let isStale: Bool
    let activityID: String
    let startId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            RelayDoseTakenButton(state: state, activityID: activityID, startId: startId)
        }
        .padding(16)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "pills.fill")
                .font(.title2)
                .foregroundStyle(LAColor.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(RelayDoseCopy.title(for: state, activityID: activityID, startId: startId))
                    .font(.headline)
                    .foregroundStyle(LAColor.text)
                    .lineLimit(2)
                Text(RelayDoseCopy.caption(state, isStale: isStale))
                    .font(.subheadline)
                    .foregroundStyle(state.isOverdue && !isStale ? LAColor.danger : LAColor.textSecondary)
            }
            Spacer(minLength: 0)
            if let clock = state.clock(isStale: isStale) {
                LADoseClock(clock: clock)
                    .font(.title2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(state.isOverdue ? LAColor.danger : LAColor.text)
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 72, alignment: .trailing)
            }
        }
    }
}

/// The "Taken" button of an Activity that knows its dose; nothing otherwise.
/// An entry the server named by start id fits only the Activity with that
/// `s` (#196).
private struct RelayDoseTakenButton: View {
    let state: HealthLogDoseContentState
    let activityID: String
    let startId: String?

    var body: some View {
        let bound = RelayActivityLabels.bound(to: activityID)
        if let take = RelayActivityLabels.take(bound, for: state, startId: startId) {
            TakenButton(
                intent: MarkRelayDoseTakenIntent(medicationId: take.medicationId, scheduledFor: take.slot),
                medicationName: LockScreenPrivacy.hideMedicationName() ? "" : bound?.title ?? "",
                pendingConfirm: false
            )
        }
    }
}

enum RelayDoseCopy {
    /// The title for this content state: the stored name only when it names
    /// this dose and names may show on the lock screen (R1 (3), (12)).
    static func title(for state: HealthLogDoseContentState, activityID: String, startId: String?) -> LocalizedStringKey {
        title(RelayLiveActivityLabel.shown(
            RelayActivityLabels.named(activityID),
            for: state,
            startId: startId,
            hideNames: LockScreenPrivacy.hideMedicationName()
        ))
    }

    /// The resolved name, else neutral.
    static func title(_ label: RelayLiveActivityLabel?) -> LocalizedStringKey {
        guard let label, !label.title.isEmpty else { return "la.relay.title.neutral" }
        return "\(label.title)"
    }

    static func caption(_ state: HealthLogDoseContentState, isStale: Bool) -> LocalizedStringKey {
        if isStale { return LAStrings.checkStatus }
        if state.confirmed { return LAStrings.takenConfirmation }
        // An open dose: the clock's caption, which reads no render time.
        if let caption = state.clockCaption { return LAStrings.clockCaption(caption) }
        switch state.status {
        case .taken: return LAStrings.takenConfirmation
        case .skipped: return "la.relay.status.skipped"
        case .pending, .due, .overdue, .snoozed, .unknown: return LAStrings.checkStatus
        }
    }
}
