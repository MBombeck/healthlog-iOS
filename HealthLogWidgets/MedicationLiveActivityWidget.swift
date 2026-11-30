#if canImport(ActivityKit)
    import ActivityKit
    import AppIntents
    import SwiftUI
    import WidgetKit

    /// **Medication-reminder
    /// Live Activity widget.**
    ///
    /// Renders ``MedicationActivityAttributes`` on the Lock Screen / banner
    /// and across the Dynamic Island regions. The one-tap "Genommen" button
    /// fires ``MarkDoseFromLiveActivityIntent`` via `Button(intent:)`, which —
    /// unlike the old Siri-shaped `MarkMedicationTakenIntent` — updates the
    /// running Activity in place so the green-check confirmation appears on the
    /// Lock Screen WITHOUT the app foregrounding. The tap still runs server-first
    /// inside the extension process using the shared Keychain token.
    ///
    /// **Layout (v0.10 / Walkthrough-2):** the Lock Screen header carries the
    /// name (own line) + dose·due-time secondary line on the left, with the loved
    /// countdown pinned to the TOP-RIGHT corner. Below it, a primary
    /// full-width ≥44 pt ``TakenButton`` — a med-card-style filled
    /// `RoundedRectangle` that is a TWO-STEP tap-confirm (LA2: first tap
    /// arms "Erneut tippen zum Bestätigen", second tap records). On `confirmed`
    /// the action band is replaced by a centered green-check "Genommen um HH:mm".
    ///
    /// **Styling:** the extension cannot resolve the app's asset-catalog colours,
    /// so it uses the shared, asset-catalog-free ``LAColor`` palette
    /// (`LiveActivityTokens.swift`) — monochrome chrome, status colours as
    /// signal-only (green = taken, amber = snoozed, red = overdue). No Dracula.
    struct MedicationLiveActivityWidget: Widget {
        var body: some WidgetConfiguration {
            ActivityConfiguration(for: MedicationActivityAttributes.self) { context in
                MedicationLockScreenView(context: context)
                    .activityBackgroundTint(LAColor.surface)
                    .activitySystemActionForegroundColor(LAColor.text)
            } dynamicIsland: { context in
                DynamicIsland {
                    // Expanded — long-press / tap-and-hold presentation.
                    DynamicIslandExpandedRegion(.leading) {
                        pillGlyph
                            .padding(.leading, 4)
                    }
                    DynamicIslandExpandedRegion(.trailing) {
                        expandedTrailing(for: context)
                            .padding(.trailing, 4)
                    }
                    DynamicIslandExpandedRegion(.center) {
                        // Header stands alone — name · dose on ONE headline line.
                        Text(headerLine(for: context.attributes))
                            .font(.headline)
                            .foregroundStyle(LAColor.text)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    DynamicIslandExpandedRegion(.bottom) {
                        bottomRegion(for: context)
                    }
                } compactLeading: {
                    pillGlyph
                } compactTrailing: {
                    compactCountdown(for: context)
                } minimal: {
                    MinimalGlyph(state: context.state, surface: context.surface)
                }
                .keylineTint(LAColor.accent)
            }
            // Opt into the `.small` supplemental family so the med
            // countdown + one-tap "Genommen" surface in the watchOS Smart Stack.
            // `supplementalActivityFamilies` is iOS 18.0+ (ships to our floor, no
            // #available); the OS only requests `.small` when a paired Watch is
            // present, otherwise the existing Lock-Screen / Dynamic-Island
            // presentations render unchanged. `SmallFamilyGate` routes the
            // `.small` request to the compact render.
            .supplementalActivityFamilies([.small])
        }

        // MARK: - Dynamic Island sub-views

        private var pillGlyph: some View {
            Image(systemName: "pills.fill")
                .foregroundStyle(LAColor.accent)
                .accessibilityHidden(true)
        }

        @ViewBuilder
        private func compactCountdown(
            for context: ActivityViewContext<MedicationActivityAttributes>
        ) -> some View {
            let state = context.state
            switch context.surface {
            case .taken:
                ConfirmedGlyph(confirmed: state.confirmed)
            case let .resolved(taken):
                ResolvedGlyph(taken: taken)
            case .open:
                LADoseClock(clock: state.clock)
                    .monospacedDigit()
                    .frame(minWidth: 44, maxWidth: 64)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(state.isOverdue ? LAColor.warn : LAColor.text)
                    .accessibilityLabel(LAStrings.dueAt(state.countdownTarget, timeFormatRaw: state.timeFormatRaw))
            case .snoozed:
                Image(systemName: "clock.badge.fill")
                    .foregroundStyle(LAColor.warn)
            case .unverified:
                UnverifiedGlyph()
            }
        }

        /// Expanded trailing: the loved countdown pinned top-right while
        /// pending — timer + a small remaining/overdue caption — mirroring the
        /// Lock-Screen corner placement. A green check once confirmed.
        @ViewBuilder
        private func expandedTrailing(
            for context: ActivityViewContext<MedicationActivityAttributes>
        ) -> some View {
            let state = context.state
            switch context.surface {
            case .taken:
                ConfirmedGlyph(confirmed: state.confirmed)
            case let .resolved(taken):
                ResolvedGlyph(taken: taken)
            case .snoozed:
                Image(systemName: "clock.badge.fill")
                    .foregroundStyle(LAColor.warn)
            case .unverified:
                UnverifiedGlyph()
            case .open:
                ClockWithCaption(state: state)
            }
        }

        @ViewBuilder
        private func bottomRegion(
            for context: ActivityViewContext<MedicationActivityAttributes>
        ) -> some View {
            let state = context.state
            let surface = context.surface
            switch surface {
            case .taken:
                confirmationLabel(confirmed: state.confirmed)
                    .frame(maxWidth: .infinity)
            case let .resolved(taken):
                ResolvedLabel(taken: taken)
                    .frame(maxWidth: .infinity)
            case .snoozed:
                Label(LAStrings.snoozed, systemImage: "clock.badge.fill")
                    .font(.subheadline)
                    .foregroundStyle(LAColor.warn)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .open, .unverified:
                // Countdown now lives in the expanded trailing region;
                // the bottom is the full-width "Genommen" affordance.
                if surface.showsAction {
                    TakenButton(
                        attributes: context.attributes,
                        pendingConfirm: state.pendingConfirm
                    )
                } else {
                    UnverifiedLabel()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }

        /// The single header line — "Name · Dose" — so the name no longer
        /// competes with a stacked sub-line. The dose is omitted when empty
        /// (W-B188 lock-screen-privacy opt-out bakes an empty dose), so the
        /// generic-name render reads "Medication reminder" without a dangling
        /// separator.
        private func headerLine(for attributes: MedicationActivityAttributes) -> String {
            attributes.doseText.isEmpty
                ? attributes.medicationName
                : "\(attributes.medicationName), \(attributes.doseText)"
        }

        /// Build the in-place ``MarkDoseFromLiveActivityIntent`` from the
        /// Activity's static attributes. Records against `intakeScheduledFor` so
        /// the row de-dupes with the in-app card; updates the Activity in place so
        /// the green check appears without the app foregrounding.
        static func confirmIntent(
            for attributes: MedicationActivityAttributes
        ) -> MarkDoseFromLiveActivityIntent {
            MarkDoseFromLiveActivityIntent(
                medicationId: attributes.medicationId,
                scheduledFor: attributes.intakeScheduledFor
            )
        }

        private func confirmationLabel(confirmed: Bool) -> some View {
            ConfirmationCheck(confirmed: confirmed)
        }
    }

    // MARK: - "Genommen" action button (LA2 two-step + LA3 med-card style)

    /// The Live-Activity "Genommen" button — shared by the Lock Screen + the
    /// Dynamic-Island expanded bottom region.
    ///
    /// When `pendingConfirm` is `false` the button
    /// reads "Genommen"; the FIRST tap fires the intent which flips the
    /// Activity into the armed state, re-rendering this button as "Erneut
    /// tippen zum Bestätigen". Only the SECOND tap (this armed render) records
    /// the intake. One accidental tap therefore never records a dose.
    ///
    /// Instead of the prior `.borderedProminent` (white
    /// text on a light-gray system fill — barely legible on the dark Lock
    /// Screen), this mirrors the med-card "Genommen" affordance: a filled
    /// `RoundedRectangle` in `LAColor.accent` (the monochrome primary —
    /// near-black in light, near-white in dark) with the label in the inverted
    /// `surface` colour + a hairline border, so it stays legible in the dark
    /// Lock-Screen context. The armed state inverts (accent outline + accent
    /// label on a faint fill) so the two steps read distinctly.
    ///
    /// Generic over the intent: the relay's Activity uses the same button
    /// with ``MarkRelayDoseTakenIntent``. `medicationName` is empty where the
    /// name stays off the lock screen; the hint then names no medication.
    struct TakenButton<Intent: AppIntent>: View {
        let intent: Intent
        let medicationName: String
        let pendingConfirm: Bool

        var body: some View {
            Button(intent: intent) {
                Label(
                    pendingConfirm ? LAStrings.confirmTaken : LAStrings.taken,
                    systemImage: pendingConfirm ? "checkmark.circle" : "checkmark"
                )
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                // Shared dark-pill construction (extracted to
                // `LAMedTakenPillStyle`), now the single source of truth this
                // and the NextDose widget both apply.
                .laMedTakenPill(pendingConfirm: pendingConfirm)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pendingConfirm ? LAStrings.confirmTaken : LAStrings.taken)
            .accessibilityHint(
                pendingConfirm
                    ? Text(LAStrings.confirmTakenHint)
                    : Text(medicationName.isEmpty ? "" : LAStrings.takenHint(medicationName))
            )
        }
    }

    extension TakenButton where Intent == MarkDoseFromLiveActivityIntent {
        init(attributes: MedicationActivityAttributes, pendingConfirm: Bool) {
            self.init(
                intent: MedicationLiveActivityWidget.confirmIntent(for: attributes),
                medicationName: attributes.medicationName,
                pendingConfirm: pendingConfirm
            )
        }
    }

    // MARK: - Minimal glyph (Dynamic Island)

    /// Minimal presentation — a single glyph carries the whole signal.
    /// Pending → pill; confirmed/taken → green check that morphs + bounces in
    /// (bounce suppressed under Reduce Motion).
    private struct MinimalGlyph: View {
        let state: MedicationActivityAttributes.ContentState
        let surface: MedicationActivityAttributes.ContentState.Surface
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let confirmed = surface.isSettled
            Image(systemName: confirmed ? "checkmark.circle.fill" : "pills.fill")
                .foregroundStyle(confirmed ? LAColor.success : LAColor.accent)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : state.confirmed)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Confirmed glyph (Dynamic Island green check)

    /// The green `checkmark.circle.fill` shown in the Dynamic Island
    /// (compact-trailing / expanded-trailing / minimal) once a dose is
    /// confirmed. Bounces in by default; under Reduce Motion the bounce is
    /// suppressed (the colour + glyph still carry the success signal).
    private struct ConfirmedGlyph: View {
        var confirmed: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(LAColor.success)
                .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : confirmed)
                .accessibilityLabel(LAStrings.takenAccessibility)
        }
    }

    // MARK: - Confirmation check (shared green-check moment)

    /// The green-check success swap shown on the Lock Screen + expanded DI once a
    /// dose is confirmed. Bounce + scale-up by default; cross-fade under Reduce
    /// Motion. The colour-change + glyph still communicate success without motion.
    ///
    /// **Bughunt 5, N8 — no clock in the confirmation.** It read "Taken at"
    /// with the dose's SCHEDULED time (`intakeScheduledFor`), so a tap at
    /// 10:37 on the 08:00 dose confirmed "08:00" while the intake was booked
    /// at 10:37. The Activity does not carry the booking instant, so the
    /// check says "Taken" without a time.
    private struct ConfirmationCheck: View {
        let confirmed: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Label {
                Text(LAStrings.takenConfirmation)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            .font(.title3.weight(.semibold))
            .foregroundStyle(LAColor.success)
            .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? false : confirmed)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            .accessibilityLabel(LAStrings.takenAccessibility)
        }
    }

    // MARK: - Lock-Screen / banner

    private struct MedicationLockScreenView: View {
        let context: ActivityViewContext<MedicationActivityAttributes>
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var surface: MedicationActivityAttributes.ContentState.Surface {
            context.surface
        }

        private var isConfirmed: Bool {
            surface.isSettled
        }

        var body: some View {
            // When the OS requests the supplemental `.small` family
            // (watchOS Smart Stack), render the compact countdown + one-tap
            // variant via `SmallFamilyGate`; every other presentation
            // (Lock-Screen / banner / `.medium`) keeps the full layout. The
            // `activityFamily` environment is iOS 18.0+, so no #available is
            // needed — devices without a paired Watch only ever see the default
            // family and stay on `lockScreenBody`.
            SmallFamilyGate(context: context, fallback: { AnyView(lockScreenBody) })
        }

        private var lockScreenBody: some View {
            VStack(alignment: .leading, spacing: 12) {
                header

                switch surface {
                case .taken:
                    ConfirmationCheck(confirmed: context.state.confirmed)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                case let .resolved(taken):
                    ResolvedLabel(taken: taken)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                case .snoozed:
                    Label(LAStrings.snoozed, systemImage: "clock.badge.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LAColor.warn)
                case .unverified:
                    // Stale or unknown: "Check status", nothing counts up.
                    UnverifiedLabel()
                    if surface.showsAction {
                        actionBand
                    }
                case .open:
                    actionBand
                }
            }
            .padding(16)
        }

        /// Header band — name stands alone on the left; the loved countdown is
        /// pinned to the TOP-RIGHT corner so it no longer sits under the
        /// name and the vertical rhythm tightens.
        private var header: some View {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "pills.fill")
                    .font(.title2)
                    .foregroundStyle(LAColor.accent)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.medicationName)
                        .font(.headline)
                        .foregroundStyle(LAColor.text)
                        .lineLimit(2)
                    Text(metaLine)
                        .font(.subheadline)
                        .foregroundStyle(LAColor.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if surface.showsClock {
                    cornerCountdown
                }
            }
        }

        /// The clock in the top-right corner with its caption beneath,
        /// right-aligned. An Activity that can no longer vouch for the dose
        /// shows none (`surface`, #190 5.4).
        private var cornerCountdown: some View {
            ClockWithCaption(state: context.state)
        }

        /// Dose · due-time, or just the dose once taken (the due time is moot).
        /// The dose is omitted when empty (W-B188 lock-screen-privacy opt-out),
        /// so the redacted render shows only the due time without a dangling
        /// separator.
        private var metaLine: String {
            let dose = context.attributes.doseText
            // The due time is moot once settled and unknown without a state.
            if isConfirmed || context.state.status == .unknown {
                return dose
            }
            let due = LAStrings.dueAt(context.attributes.scheduledFireDate, timeFormatRaw: context.state.timeFormatRaw)
            return dose.isEmpty ? due : "\(dose), \(due)"
        }

        private var actionBand: some View {
            TakenButton(
                attributes: context.attributes,
                pendingConfirm: context.state.pendingConfirm
            )
        }
    }

    // MARK: - Clock with caption

    /// The clock and its caption, as the Lock Screen corner and the expanded
    /// Dynamic Island show them. Both come from ``DoseActivityClock``: nothing
    /// here reads the time of the render, so the pair is right before and
    /// after the due time without an update.
    ///
    /// Danger styling reads the server-gated flag the app computed with the
    /// same composition the in-app card uses, never `Date.now > target`: a
    /// weekly medication whose next dose is weeks away must read neutral
    /// (the Trulicity family of bugs).
    private struct ClockWithCaption: View {
        let state: MedicationActivityAttributes.ContentState

        var body: some View {
            if let clock = state.clock {
                VStack(alignment: .trailing, spacing: 1) {
                    LADoseClock(clock: clock)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(state.isOverdue ? LAColor.warn : LAColor.text)
                        .multilineTextAlignment(.trailing)
                    Text(LAStrings.clockCaption(clock.caption))
                        .font(.caption2)
                        .foregroundStyle(state.isOverdue ? LAColor.warn : LAColor.textSecondary)
                }
                .frame(minWidth: 52, alignment: .trailing)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(LAStrings.clockAccessibilityLabel(clock, timeFormatRaw: state.timeFormatRaw))
            }
        }
    }

    // MARK: - Small supplemental family (watchOS Smart Stack)

    /// Reads the `activityFamily` environment (iOS 18.0+) and routes the
    /// `.small` family to the compact ``SmallFamilyView`` while every other
    /// family (`.medium`, the default Lock-Screen presentation) falls back to
    /// the supplied closure.
    private struct SmallFamilyGate: View {
        let context: ActivityViewContext<MedicationActivityAttributes>
        let fallback: () -> AnyView
        @Environment(\.activityFamily) private var activityFamily

        var body: some View {
            if activityFamily == .small {
                SmallFamilyView(context: context)
            } else {
                fallback()
            }
        }
    }

    /// Compact `.small`-family render for the watchOS Smart Stack: pill glyph +
    /// med name + countdown, with the same one-tap ``MarkDoseFromLiveActivityIntent``
    /// "Genommen" button the Lock Screen uses. Confirmed state collapses to a
    /// green check so a tap on the watch reflects immediately.
    private struct SmallFamilyView: View {
        let context: ActivityViewContext<MedicationActivityAttributes>

        var body: some View {
            let surface = context.surface
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "pills.fill")
                        .foregroundStyle(LAColor.accent)
                        .accessibilityHidden(true)
                    Text(context.attributes.medicationName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LAColor.text)
                        .lineLimit(1)
                }
                if case let .resolved(taken) = surface {
                    ResolvedGlyph(taken: taken)
                        .font(.title3)
                } else if surface.isSettled {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(LAColor.success)
                        .accessibilityLabel(LAStrings.taken)
                } else {
                    // #188 (6): hidden while snoozed, like every other surface;
                    // hidden too once the state is stale or unknown.
                    if surface.showsClock {
                        LADoseClock(clock: context.state.clock)
                            .font(.caption.monospacedDigit())
                            // Server-gated overdue flag, not Date.now > target.
                            .foregroundStyle(
                                context.state.isOverdue ? LAColor.warn : LAColor.text
                            )
                            .multilineTextAlignment(.center)
                    } else if surface != .snoozed {
                        UnverifiedGlyph()
                    }
                    if surface.showsAction {
                        Button(intent: MarkDoseFromLiveActivityIntent(
                            medicationId: context.attributes.medicationId,
                            scheduledFor: context.attributes.intakeScheduledFor
                        )) {
                            Text(LAStrings.taken)
                                .font(.caption2.weight(.semibold))
                        }
                        .tint(LAColor.accent)
                    }
                }
            }
            .padding(8)
        }
    }
#endif
