import SwiftUI

/// Today's medication doses — confirm intake from the wrist. Each actionable
/// dose taps to a Genommen / Später / Übersprungen choice that the phone
/// records server-first. Taken doses dim with a check.
struct WatchMedicationsView: View {
    @Environment(WatchConnectivityClient.self) private var client
    @State private var pendingChoice: WatchSnapshot.Dose?

    var body: some View {
        NavigationStack {
            // Re-rendered at midnight and when the snapshot ages out, so a screen
            // left open never offers yesterday's doses as today's.
            let now = Date()
            // H2: and at each dose time where its state stops being trusted.
            let boundaries = client.snapshot.todayBoundaries(after: now) + client.snapshot.doseTrustBoundaries(after: now)
            TimelineView(.explicit([now] + boundaries.sorted())) { context in
                content(now: context.date)
            }
            .navigationTitle("Today")
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        if !client.hasReceived {
            WatchMessageState(title: "Syncing…", systemImage: "arrow.triangle.2.circlepath")
        } else if !client.signedIn {
            WatchMessageState(title: "Sign in on your iPhone", systemImage: "iphone")
        } else if client.snapshot.isStaleForToday(now: now) {
            // Yesterday's doses must not read as today's, nor be tappable.
            WatchMessageState(title: "Open HealthLog on your iPhone", systemImage: "iphone")
        } else {
            List {
                complianceHeader
                if actionableDoses.isEmpty {
                    WatchMessageState(title: "All done", systemImage: "checkmark.circle")
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(actionableDoses) { dose in
                        Button { pendingChoice = dose } label: {
                            DoseRow(
                                dose: dose,
                                actionState: client.intakeActions[dose.id],
                                untrustedAsOf: untrustedAsOf(dose, now: now)
                            )
                        }
                    }
                }
                if !takenDoses.isEmpty {
                    Section(MedicationDosePhase.taken.title) {
                        ForEach(takenDoses) { dose in
                            DoseRow(dose: dose, takenStyle: true, actionState: client.intakeActions[dose.id])
                        }
                    }
                }
            }
            .confirmationDialog(
                pendingChoice?.medicationName ?? "",
                isPresented: choiceBinding,
                titleVisibility: .visible
            ) {
                // Term list (#191): actions as verbs, the snooze with the
                // account's span the phone sent.
                if let dose = pendingChoice {
                    Button(MedicationDoseWords.take) { client.markIntake(dose, status: .taken) }
                    Button(MedicationDoseWords.snooze(minutes: client.snapshot.snoozeMinutes)) {
                        client.markIntake(dose, status: .snoozed)
                    }
                    Button(MedicationDoseWords.skip, role: .destructive) { client.markIntake(dose, status: .skipped) }
                }
            }
        }
    }

    /// Today's dose progress — deliberately NOT a compliance percentage. The
    /// phone Compliance Widget paints the multi-day SERVER ledger %; this is a
    /// "Today" surface, so showing a same-looking but today-only "%" here read as
    /// a second, diverging compliance number across glanceable surfaces
    /// (coherence audit C3). The honest today metric is "X von Y genommen"; it
    /// turns green when every dose for today is done (the all-done affordance the
    /// old percentage carried), with no compliance-% claim to drift from.
    private var complianceHeader: some View {
        HStack {
            Text("\(client.snapshot.takenCount) of \(client.snapshot.scheduledCount) taken")
                .privacySensitive()
                .font(.hlCaption)
                .foregroundStyle(
                    client.snapshot.scheduledCount > 0 && client.snapshot.complianceFraction >= 1
                        ? LAColor.success : LAColor.textSecondary
                )
            Spacer()
        }
        .listRowBackground(Color.clear)
    }

    /// Actionable = not yet taken/skipped, and not optimistically just-acted.
    private var actionableDoses: [WatchSnapshot.Dose] {
        client.snapshot.doses.filter { $0.isActionable && !client.pendingIntakeIDs.contains($0.id) }
    }

    /// H2: the time the dose state is from, when a due dose may have been
    /// taken elsewhere since (``WatchSnapshot/isDoseStateUntrusted(for:now:)``).
    /// The row stays tappable; the phone answers "already taken".
    private func untrustedAsOf(_ dose: WatchSnapshot.Dose, now: Date) -> Date? {
        client.snapshot.isDoseStateUntrusted(for: dose, now: now) ? client.snapshot.dosesAsOf : nil
    }

    private var takenDoses: [WatchSnapshot.Dose] {
        client.snapshot.doses.filter { $0.isTaken || client.pendingIntakeIDs.contains($0.id) }
    }

    private var choiceBinding: Binding<Bool> {
        Binding(
            get: { pendingChoice != nil },
            set: { if !$0 { pendingChoice = nil } }
        )
    }
}

private struct DoseRow: View {
    let dose: WatchSnapshot.Dose
    var takenStyle: Bool = false
    /// WW/F2,F6 — the honest state of a watch-originated mark for this dose,
    /// or `nil` if none is in flight.
    var actionState: WatchConnectivityClient.ActionState?
    /// H2 — set when the dose is due but its state is older than the trust
    /// rule allows: the row names the time the state is from.
    var untrustedAsOf: Date?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: WatchMetrics.rowSpacing) {
            Image(systemName: takenStyle ? "checkmark.circle.fill" : (dose.isInjection ? "syringe" : "pills"))
                .font(.body)
                .foregroundStyle(takenStyle ? LAColor.success : LAColor.text)
                .frame(width: WatchMetrics.rowIconSide, height: WatchMetrics.rowIconSide)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                Text(dose.medicationName)
                    .font(.hlBody)
                    .foregroundStyle(LAColor.text)
                    .lineLimit(1)
                HStack(spacing: HLSpace.xs) {
                    if !dose.doseText.isEmpty {
                        Text(dose.doseText)
                    }
                    Text(dose.scheduledAt, format: .dateTime.hour().minute())
                    statusLabel
                }
                .font(.hlCaption)
                .foregroundStyle(LAColor.textSecondary)
                .lineLimit(1)
            }
            // Name, dose and time are redacted with the wrist down (Always
            // On), like the complications.
            .privacySensitive()
            Spacer(minLength: 0)
            statusGlyph
                .accessibilityHidden(true)
        }
        .opacity(takenStyle ? 0.6 : 1)
        // #305 — one VoiceOver element per dose: name, dose and time from
        // the texts, the state the glyphs show spoken as the value.
        .accessibilityElement(children: .combine)
        .accessibilityValue(spokenState)
    }

    /// The state the glyphs paint, as words. Waiting to sync and not saved
    /// already read from the caption line, so they add nothing here.
    private var spokenState: Text {
        if actionState == .pending { return Text("Sending…") }
        if takenStyle { return Text("Taken") }
        return Text(verbatim: "")
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch actionState {
        case .queued: Text("(will sync)")
        case .failed: Text("(not saved)")
        default:
            if let untrustedAsOf {
                Text("As of \(untrustedAsOf.formatted(date: .omitted, time: .shortened))")
            }
        }
    }

    @ViewBuilder
    private var statusGlyph: some View {
        switch actionState {
        case .pending:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.caption)
                .foregroundStyle(LAColor.textSecondary)
                .symbolEffect(.pulse, isActive: !reduceMotion)
        case .queued:
            Image(systemName: "clock.badge.checkmark")
                .font(.caption)
                .foregroundStyle(LAColor.warn)
        case .failed:
            Image(systemName: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(LAColor.warn)
        case .saved, .none:
            EmptyView()
        }
    }
}
