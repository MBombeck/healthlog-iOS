import SwiftUI

/// Today's medication doses — confirm intake from the wrist. Each actionable
/// dose taps to a Genommen / Später / Übersprungen choice that the phone
/// records server-first. Taken doses dim with a check; a snoozed one stays
/// open with its new time, a skipped one leaves the list (#364).
struct WatchMedicationsView: View {
    @Environment(WatchConnectivityClient.self) private var client
    @Environment(WatchNavigator.self) private var navigator
    @State private var pendingChoice: WatchSnapshot.Dose?
    /// The doses of one time, while "Mark all as taken" asks (#368).
    @State private var pendingGroup: [WatchSnapshot.Dose] = []

    var body: some View {
        NavigationStack {
            // Re-rendered at midnight and when the snapshot ages out, so a screen
            // left open never offers yesterday's doses as today's, and at each
            // dose time, where its state can stop being trusted (H2). And when
            // a snooze runs out, so its row stops naming that time.
            let now = Date()
            let boundaries = client.snapshot.doseMoments(after: now) + snoozeEnds(after: now) + client.doseTracker.moments(after: now)
            TimelineView(.explicit([now] + boundaries.sorted())) { context in
                content(now: context.date)
            }
            .navigationTitle("Today")
        }
        // Another account's doses are not this one's to answer.
        .onChange(of: client.snapshot.ownerHash) {
            pendingChoice = nil
            pendingGroup = []
        }
        // The button of the dose widget opened the app: straight to the choice
        // for its dose, unless that is settled by now (#320).
        .onChange(of: client.requestedChoice, initial: true) { _, requested in
            guard let requested else { return }
            client.requestedChoice = nil
            pendingChoice = client.doseTracker.doseToSend(for: requested.dose, in: client.snapshot, now: Date())
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        if !client.hasReceived {
            WatchMessageState(title: "Syncing…", systemImage: "arrow.triangle.2.circlepath")
        } else if !client.signedIn {
            WatchMessageState(title: "Sign in on your iPhone", systemImage: "iphone")
        } else if let doses = listed(at: now) {
            // After midnight these are the doses the phone sent ahead for the
            // new day (#366); their count is not known here.
            let isToday = !client.snapshot.isStaleForToday(now: now)
            let actionableDoses = doses.filter { client.doseTracker.display(of: $0, now: now).isOpen }
            let waitingDoses = doses.filter { [.sending, .unsure].contains(client.doseTracker.display(of: $0, now: now)) }
            let doneDoses = doses.filter { client.doseTracker.display(of: $0, now: now) == .taken }
            let lostDoses = client.doseTracker.notSaved(besides: client.snapshot.doses(on: now) ?? [])
            // #371: double tap asks about one dose. It opens the choice and
            // never books; while a choice is open it is off.
            let asked = navigator.tab == .medications && pendingChoice == nil && pendingGroup.isEmpty
                ? client.snapshot.doseForGesture(among: actionableDoses, now: now, tracker: client.doseTracker)?.id : nil
            List {
                header(isToday: isToday, now: now)
                notSavedRows(lostDoses, now: now)
                if actionableDoses.isEmpty, waitingDoses.isEmpty {
                    // An earlier dose that was not saved is nothing done.
                    if lostDoses.isEmpty { nothingOpen(isToday: isToday) }
                } else {
                    openRows(actionableDoses, asked: asked, now: now)
                }
                waitingRows(waitingDoses, now: now)
                if !doneDoses.isEmpty {
                    Section(MedicationDosePhase.taken.title) {
                        ForEach(doneDoses) { dose in
                            DoseRow(dose: dose, takenStyle: true, actionState: client.doseTracker.state(of: dose.id), now: now)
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
            } message: {
                // The row may be out of sight after a double tap, and one
                // medication can have two open doses.
                if let dose = pendingChoice {
                    DoseRow.slotTime(of: dose, now: now)
                }
            }
            .confirmationDialog("Mark all as taken", isPresented: groupBinding, titleVisibility: .visible) {
                let group = pendingGroup
                Button("Mark all as taken") { client.markAllTaken(group) }
            } message: {
                Text(verbatim: pendingGroup.map(\.medicationName).joined(separator: "\n"))
            }
        } else {
            // Yesterday's doses must not read as today's, nor be tappable.
            WatchMessageState(title: "Open HealthLog on your iPhone", systemImage: "iphone")
        }
    }

    /// The profile's zone while the watch runs on another clock, and the count
    /// of the day.
    @ViewBuilder
    private func header(isToday: Bool, now: Date) -> some View {
        if let note = ReadingTimeZone.note(now: now, clock: DoseRow.clock) {
            Text(verbatim: note)
                .font(.hlCaption)
                .foregroundStyle(LAColor.textSecondary)
                .listRowBackground(Color.clear)
        }
        if isToday, client.snapshot.scheduledCount > 0 { complianceHeader }
    }

    /// The doses still to take, and under several of one time the row that
    /// marks them together.
    @ViewBuilder
    private func openRows(_ doses: [WatchSnapshot.Dose], asked: String?, now: Date) -> some View {
        let bundles = WatchDoseBundle.bundles(of: doses, now: now)
        ForEach(doses) { dose in
            Button { pendingChoice = dose } label: {
                DoseRow(
                    dose: dose,
                    actionState: client.doseTracker.state(of: dose.id),
                    snoozedUntil: snoozedUntil(dose, now: now),
                    untrustedAsOf: untrustedAsOf(dose, now: now),
                    now: now
                )
            }
            .handGestureShortcut(.primaryAction, isEnabled: dose.id == asked)
            if let bundle = bundles.first(where: { $0.doses.last?.id == dose.id }) {
                Button { pendingGroup = bundle.doses } label: {
                    Label("Mark all as taken", systemImage: "checklist")
                        .font(.hlBody)
                        .foregroundStyle(LAColor.text)
                }
            }
        }
    }

    /// Only the phone's own list of today can be all done.
    private func nothingOpen(isToday: Bool) -> some View {
        Group {
            if isToday, client.snapshot.scheduledCount > 0 {
                WatchMessageState(title: "All done", systemImage: "checkmark.circle")
            } else if isToday, client.snapshot.dosesAsOf != nil {
                WatchMessageState(title: "widget.next_dose.empty", systemImage: "calendar")
            } else {
                WatchMessageState(title: "Open HealthLog on your iPhone", systemImage: "iphone")
            }
        }
        .listRowBackground(Color.clear)
    }

    /// Tapped here and not answered by the phone: neither open nor taken.
    private func waitingRows(_ doses: [WatchSnapshot.Dose], now: Date) -> some View {
        ForEach(doses) { dose in
            DoseRow(
                dose: dose, actionState: .pending, isUnsure: client.doseTracker.display(of: dose, now: now) == .unsure, now: now
            )
            .listRowBackground(Color.clear)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if client.doseTracker.canPutAway(doseID: dose.id, now: now) { hideButton(dose) }
            }
        }
    }

    private func hideButton(_ dose: WatchSnapshot.Dose) -> some View {
        Button { client.putAway(dose) } label: { Label("Hide", systemImage: "eye.slash") }
    }

    /// Of an earlier day, and not in the record (#386). Only the iPhone
    /// can still add it; the row stays until it is swiped away.
    private func notSavedRows(_ doses: [WatchSnapshot.Dose], now: Date) -> some View {
        ForEach(doses) { dose in
            DoseRow(dose: dose, actionState: .failed, isLost: true, now: now)
                .listRowBackground(Color.clear)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    hideButton(dose)
                }
        }
    }

    /// The day's doses, and those tapped before midnight that the phone has
    /// not answered yet. `nil` when neither is known.
    private func listed(at now: Date) -> [WatchSnapshot.Dose]? {
        let day = client.snapshot.doses(on: now)
        let unanswered = client.doseTracker.unanswered(besides: day ?? [])
        let isEmpty = unanswered.isEmpty && client.doseTracker.notSaved(besides: day ?? []).isEmpty
        return day == nil && isEmpty ? nil : unanswered + (day ?? [])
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

    /// The time a snoozed dose was moved to, while it is ahead.
    private func snoozedUntil(_ dose: WatchSnapshot.Dose, now: Date) -> Date? {
        guard case let .open(until) = client.doseTracker.display(of: dose, now: now) else { return nil }
        return until
    }

    private func snoozeEnds(after now: Date) -> [Date] {
        (client.snapshot.doses(on: now) ?? []).compactMap { snoozedUntil($0, now: now) }
    }

    /// H2: the time the dose state is from, when a due dose may have been
    /// taken elsewhere since (``WatchSnapshot/isDoseStateUntrusted(for:now:)``).
    /// The row stays tappable; the phone answers "already taken".
    private func untrustedAsOf(_ dose: WatchSnapshot.Dose, now: Date) -> Date? {
        client.snapshot.isDoseStateUntrusted(for: dose, now: now) ? dose.asOf ?? client.snapshot.dosesAsOf : nil
    }

    private var groupBinding: Binding<Bool> {
        Binding(
            get: { !pendingGroup.isEmpty },
            set: { if !$0 { pendingGroup = [] } }
        )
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
    /// The time a snoozed dose was moved to.
    var snoozedUntil: Date?
    /// H2 — set when the dose is due but its state is older than the trust
    /// rule allows: the row names the time the state is from.
    var untrustedAsOf: Date?
    /// The phone has not answered the tap for too long (P6).
    var isUnsure = false
    /// The dose is of an earlier day and was not saved.
    var isLost = false
    /// The time the row is drawn for: a dose of the evening before says so.
    let now: Date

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
                    Self.slotTime(of: dose, now: now)
                    statusLabel
                }
                .font(.hlCaption)
                .foregroundStyle(LAColor.textSecondary)
                .lineLimit(1)
                if isUnsure {
                    Text("Not sure this was saved. Please check on your iPhone.")
                        .font(.hlCaption)
                        .foregroundStyle(LAColor.warn)
                }
                if isLost {
                    Text("Not saved. Please check on your iPhone.")
                        .font(.hlCaption)
                        .foregroundStyle(LAColor.warn)
                }
                if let snoozedUntil {
                    Text(MedicationDoseWords.snoozedUntil(DoseRow.clock(snoozedUntil)))
                        .font(.hlCaption)
                        .foregroundStyle(LAColor.textSecondary)
                        .lineLimit(2)
                }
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
        // The unsure row says it in its own line.
        if isUnsure { return Text(verbatim: "") }
        if actionState == .pending { return Text("Sending…") }
        if takenStyle { return Text("Taken") }
        return Text(verbatim: "")
    }

    static func slotTime(of dose: WatchSnapshot.Dose, now: Date) -> Text {
        Calendar.person.startOfDay(for: now) > dose.scheduledAt
            ? Text(WatchValueDate.text(dose.scheduledAt, at: now))
            : Text(verbatim: clock(dose.scheduledAt))
    }

    /// Hour and minute in the person's zone.
    static func clock(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(timeZone: .person).hour().minute())
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch actionState {
        case .pending where !isUnsure: Text("Sending…")
        case .queued: Text("(will sync)")
        case .failed where !isLost: Text("(not saved)")
        default:
            if let untrustedAsOf {
                // The phone knows this dose from the plan alone: no time to name.
                if untrustedAsOf == .distantPast {
                    Text("Open HealthLog on your iPhone")
                } else {
                    Text("As of \(WatchValueDate.text(untrustedAsOf, at: now))")
                }
            } else if let phase = dose.phase.flatMap(MedicationDosePhase.init(rawValue:)), !takenStyle, snoozedUntil == nil,
                      phase == .overdue || phase == .missed
            {
                // The phone's own word, never one graded on the wrist.
                Text(phase.title)
            }
        }
    }

    @ViewBuilder
    private var statusGlyph: some View {
        switch actionState {
        case .pending where isUnsure:
            Image(systemName: "questionmark.circle")
                .font(.caption)
                .foregroundStyle(LAColor.warn)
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
