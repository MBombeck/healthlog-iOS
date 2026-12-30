import AppIntents
import SwiftUI
import WidgetKit

/// **Next-scheduled-dose widget.**
///
/// Home-screen (`systemSmall` / `systemMedium`) + Lock-Screen
/// (`accessoryRectangular` / `accessoryCircular`). Paints the soonest due
/// (or currently-overdue) medication + its time from the App Group
/// snapshot the app writes — no network in the widget process. On the
/// Home-screen sizes it carries an inline interactive "Genommen"
/// `Button(intent:)` that fires the already-shipped
/// ``MarkMedicationTakenIntent`` (server-first, runs in the extension
/// process via the shared Keychain token). The Lock-Screen accessory
/// variants are non-interactive glanceable per the accessory contract.
struct NextDoseWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.nextDose, provider: NextDoseProvider()) { entry in
            NextDoseWidgetView(entry: entry)
                .containerBackground(LAColor.surface, for: .widget)
        }
        .configurationDisplayName(Text("widget.next_dose.title"))
        .description(Text("widget.next_dose.description"))
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryCircular
        ])
    }
}

// MARK: - Timeline entry + provider

/// One frame of the next-dose timeline. `Sendable` (value type of
/// `Sendable` members) so it crosses the nonisolated `TimelineProvider`
/// boundary cleanly under Swift 6 strict concurrency.
struct NextDoseEntry: TimelineEntry {
    let date: Date
    let dose: WidgetSnapshot.NextDose?

    /// Whether the current dose's "Genommen"
    /// button is armed for confirm (first tap landed). When `true` the button
    /// renders "Bestätigen?"; a fresh tap on this state commits the intake.
    /// Read from the App Group pending-confirm marker at timeline-build time;
    /// a stale marker reads `false` so the button auto-reverts.
    let pendingConfirm: Bool

    /// **W-B183 coherence — the app's resolved `HLTimeFormat` raw value**
    /// carried in the snapshot, so the widget renders the dose time with the
    /// SAME clock (12h / 24h / auto) the app does. Defaults to "AUTO".
    var timeFormatRaw: String = "AUTO"

    /// `true` when the backing snapshot's `generatedAt`
    /// is older than ``WidgetTimelinePolicy/nextDoseStaleThreshold`` (the app
    /// hasn't refreshed it in a long time — e.g. no BGTask over a weekend). The
    /// view then paints the neutral "open the app" state instead of a stale
    /// dose, and `dose` is forced to `nil` so the interactive "Genommen" button
    /// is suppressed (no intake recorded against a slot that has long passed).
    var isStale: Bool = false

    /// What the last "Taken" tap on this dose did, until the app has written
    /// a newer snapshot (``WidgetDoseOutcomeStore``).
    var outcome: WidgetDoseOutcomeStore.Kind?

    /// The medications module is switched off (``WidgetModuleGate``): no dose,
    /// no button, the calm switched-off state.
    var moduleOff = false

    /// The one decision all four families render.
    var presentation: NextDosePresentation {
        NextDosePresentation.decide(isStale: isStale, hasDose: dose != nil, outcome: outcome)
    }

    /// Smart Stack ranking: high around the slot, low otherwise, zero without
    /// an open dose or once a tap saved it (``NextDoseRelevance``).
    var relevance: TimelineEntryRelevance? {
        TimelineEntryRelevance(score: NextDoseRelevance.relevance(
            for: dose?.scheduledAt,
            now: date,
            settled: outcome?.settlesDose ?? false
        ))
    }
}

/// Reads the App Group snapshot + builds a refresh timeline. The timeline
/// reloads at the dose's scheduled time (so an overdue → "now" transition
/// repaints) and on a periodic cadence as a backstop; the app also calls
/// `WidgetCenter.reloadTimelines` on every intake change for immediacy.
struct NextDoseProvider: TimelineProvider {
    private let store: WidgetSnapshotStore
    private let pendingStore: WidgetPendingConfirmStore
    private let outcomeStore: WidgetDoseOutcomeStore

    init(
        store: WidgetSnapshotStore = WidgetSnapshotStore(),
        pendingStore: WidgetPendingConfirmStore = WidgetPendingConfirmStore(),
        outcomeStore: WidgetDoseOutcomeStore = WidgetDoseOutcomeStore()
    ) {
        self.store = store
        self.pendingStore = pendingStore
        self.outcomeStore = outcomeStore
    }

    /// The tap outcome of `dose`, or `.recorded` when the confirmation push
    /// recorded it as taken elsewhere (#189 (1)).
    static func outcome(
        store: WidgetDoseOutcomeStore,
        dose: WidgetSnapshot.NextDose?,
        snapshot: WidgetSnapshot,
        now: Date
    ) -> WidgetDoseOutcomeStore.Kind? {
        NextDosePresentation.outcome(
            dose: dose,
            snapshotGeneratedAt: snapshot.generatedAt,
            ledger: ResolvedDoseLedger().read(),
            tap: store.kind(for: dose, snapshotGeneratedAt: snapshot.generatedAt, now: now)
        )
    }

    /// M11 — the dose to name at `date`: the surfaced one, or once a tap took
    /// care of it the next open slot whose window holds `date`. A settled dose
    /// with nothing after it stays, so its "saved" line still shows.
    func surfacedDose(in snapshot: WidgetSnapshot, at date: Date, now: Date) -> WidgetSnapshot.NextDose? {
        let settled: (WidgetSnapshot.NextDose) -> Bool = { dose in
            Self.outcome(store: outcomeStore, dose: dose, snapshot: snapshot, now: now)?.settlesDose ?? false
        }
        return snapshot.surfacedDose(at: date, settled: settled) ?? snapshot.surfacedDose(at: date)
    }

    func placeholder(in _: Context) -> NextDoseEntry {
        NextDoseEntry(date: .now, dose: WidgetSnapshot.placeholder.nextDose, pendingConfirm: false)
    }

    /// The one frame of a switched-off module: no dose, so no button.
    static func moduleOffEntry(now: Date) -> NextDoseEntry {
        NextDoseEntry(date: now, dose: nil, pendingConfirm: false, moduleOff: true)
    }

    func getSnapshot(in _: Context, completion: @escaping @Sendable (NextDoseEntry) -> Void) {
        let now = Date.now
        if WidgetModuleGate.isOff(widgetKind: WidgetKind.nextDose) {
            completion(Self.moduleOffEntry(now: now))
            return
        }
        let snapshot = store.read() ?? .placeholder
        let candidate = surfacedDose(in: snapshot, at: now, now: now)
        // A snapshot the app hasn't refreshed in a long time
        // (no BGTask over a weekend) must not surface a stale dose; drop it so
        // the "open the app" state renders and the action button is suppressed.
        let stale = WidgetTimelinePolicy.isNextDoseUntrusted(
            generatedAt: snapshot.generatedAt,
            scheduledAt: candidate?.scheduledAt,
            now: now
        )
        let dose = stale ? nil : candidate
        completion(NextDoseEntry(
            date: now,
            dose: dose,
            pendingConfirm: false,
            timeFormatRaw: snapshot.timeFormatRaw,
            isStale: stale,
            outcome: Self.outcome(store: outcomeStore, dose: dose, snapshot: snapshot, now: now)
        ))
    }

    func getTimeline(in _: Context, completion: @escaping @Sendable (Timeline<NextDoseEntry>) -> Void) {
        let now = Date.now
        // The app reloads every timeline when the module comes back.
        if WidgetModuleGate.isOff(widgetKind: WidgetKind.nextDose) {
            completion(Timeline(entries: [Self.moduleOffEntry(now: now)], policy: .never))
            return
        }
        let plan = plan(now: now)
        completion(Timeline(entries: plan.entries, policy: .after(plan.reload)))
    }

    /// The frames from `now` on and when to build new ones. "My overview"
    /// names the dose by the same frames, so the two never disagree.
    func plan(now: Date) -> (entries: [NextDoseEntry], reload: Date) {
        let snapshot = store.read() ?? .placeholder
        // Suppress a stale dose (+ its live action button)
        // when the snapshot is older than the next-dose staleness cutoff.
        let stale = WidgetTimelinePolicy.isNextDoseStale(generatedAt: snapshot.generatedAt, now: now)
        let dose = stale ? nil : surfacedDose(in: snapshot, at: now, now: now)
        let outcome = Self.outcome(store: outcomeStore, dose: dose, snapshot: snapshot, now: now)
        // Armed only for the slot currently surfaced — a stale or
        // different-dose marker reads as absent so the button auto-reverts.
        let armedAt = dose.flatMap { dose in
            pendingStore.armed(for: dose.medicationId, scheduledFor: dose.scheduledAt, now: now)
                ? pendingStore.read(now: now)?.armedAt
                : nil
        }
        // The revert is its own frame at the window edge, not a reload request:
        // WidgetKit does not reload on the second, but it never shows a frame early.
        // The relevance window edges are frames too, so the Smart Stack sees
        // the score change at the edge and not at the next reload.
        let frames = NextDoseRelevance.frames(
            WidgetTimelinePolicy.pendingConfirmFrames(
                now: now,
                armedAt: armedAt,
                window: WidgetPendingConfirmStore.pendingConfirmWindow
            ),
            scheduledAt: dose?.scheduledAt,
            now: now
        )
        // M11: the later open slots get frames of their own (their surface
        // start and due time), so the widget names them without the app.
        let upcoming = stale ? [] : snapshot.upcomingFrameDates(after: now)
            .filter { date in !frames.contains { $0.date == date } }
            .map { (date: $0, armed: false) }
        let entries = (frames + upcoming).sorted { $0.date < $1.date }.map { frame in
            let frameDose = stale ? nil : surfacedDose(in: snapshot, at: frame.date, now: now)
            // #189 (7): from the due time on, a snapshot written long before
            // it can no longer vouch for the dose; that frame shows no button.
            let untrusted = stale || WidgetTimelinePolicy.isNextDoseUntrusted(
                generatedAt: snapshot.generatedAt,
                scheduledAt: frameDose?.scheduledAt,
                now: frame.date
            )
            return NextDoseEntry(
                date: frame.date,
                dose: untrusted ? nil : frameDose,
                pendingConfirm: frameDose == dose && frame.armed,
                timeFormatRaw: snapshot.timeFormatRaw,
                isStale: untrusted,
                outcome: frameDose == dose
                    ? outcome
                    : Self.outcome(store: outcomeStore, dose: frameDose, snapshot: snapshot, now: now)
            )
        }
        var reload = WidgetTimelinePolicy.nextDoseReload(after: now, scheduledAt: dose?.scheduledAt)
        // A "not saved" note leaves when its window closes.
        if outcome == .notSaved, let at = outcomeStore.read()?.at {
            reload = min(reload, max(now, at.addingTimeInterval(WidgetDoseOutcomeStore.notSavedWindow)))
        }
        return (entries, reload)
    }
}

// MARK: - Views

private struct NextDoseWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: NextDoseEntry

    private var tint: WidgetTint {
        WidgetTint(renderingMode)
    }

    var body: some View {
        if entry.moduleOff {
            WidgetModuleOffState(
                module: .medications,
                title: Text("widget.next_dose.header"),
                symbol: "pills.fill",
                surface: .nextDose
            )
        } else {
            switch family {
            case .accessoryCircular:
                accessoryCircular
            case .accessoryRectangular:
                accessoryRectangular
            case .systemMedium:
                homeMedium
            default:
                homeSmall
            }
        }
    }

    // MARK: Home-screen sizes (interactive)

    private var homeSmall: some View {
        VStack(alignment: .leading, spacing: WidgetMetrics.stackSpacing) {
            header
            Spacer(minLength: 0)
            if entry.isStale {
                staleState
            } else if let dose = entry.dose {
                doseTitle(dose)
                if isSaved {
                    savedState
                } else {
                    takenButton(dose)
                    notSavedNote
                }
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// A tap on this dose was saved or queued: no second button for it.
    private var isSaved: Bool {
        entry.presentation.isSettled
    }

    private var isQueued: Bool {
        entry.presentation == .settled(queued: true)
    }

    private var savedKey: LocalizedStringKey {
        isQueued ? "widget.next_dose.queued" : "widget.next_dose.recorded"
    }

    private var savedSymbol: String {
        isQueued ? "clock.badge.checkmark" : "checkmark.circle.fill"
    }

    private var savedState: some View {
        Label {
            Text(savedKey)
        } icon: {
            Image(systemName: savedSymbol)
                .widgetLayer(.statusSymbol, in: .nextDose)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(isQueued ? LAColor.textSecondary : LAColor.success)
        .lineLimit(2)
        .minimumScaleFactor(0.8)
    }

    @ViewBuilder
    private var notSavedNote: some View {
        if entry.outcome == .notSaved {
            Text("widget.next_dose.not_saved")
                .font(.caption2)
                .foregroundStyle(LAColor.warn)
                .lineLimit(2)
        }
    }

    private var homeMedium: some View {
        HStack(spacing: WidgetMetrics.columnSpacing) {
            VStack(alignment: .leading, spacing: WidgetMetrics.stackSpacing) {
                header
                Spacer(minLength: 0)
                if entry.isStale {
                    staleState
                } else if let dose = entry.dose {
                    doseTitle(dose)
                    notSavedNote
                } else {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            // No interactive button while stale: `entry.dose`
            // is already `nil` in that case, so the button never renders and no
            // intake can be recorded against an out-of-date slot.
            if !entry.isStale, entry.dose != nil, isSaved {
                savedState
                    .frame(maxWidth: WidgetMetrics.actionColumnWidth)
            } else if !entry.isStale, let dose = entry.dose {
                takenButton(dose)
                    .frame(maxWidth: WidgetMetrics.actionColumnWidth)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        WidgetHeader(title: Text("widget.next_dose.header"), symbol: "pills.fill", surface: .nextDose)
    }

    private func doseTitle(_ dose: WidgetSnapshot.NextDose) -> some View {
        VStack(alignment: .leading, spacing: WidgetMetrics.lineSpacing) {
            // Redact the PHI med name on a locked Home-screen
            // widget, consistent with the lock-screen accessory below.
            Text(dose.medicationName)
                .font(.headline)
                .foregroundStyle(LAColor.text)
                .lineLimit(1)
                .privacySensitive()
            Text(dueLine(dose))
                .font(.caption)
                .foregroundStyle(LAColor.textSecondary)
                .lineLimit(1)
        }
    }

    /// The two-step "Genommen" affordance,
    /// mirroring the Live Activity's `TakenButton`. When not armed it reads
    /// "Genommen"; the first tap arms the App Group pending-confirm marker and
    /// reloads, re-rendering this as "Bestätigen?" — only a fresh tap on that
    /// armed state records the intake. One accidental tap never records a dose.
    private func takenButton(_ dose: WidgetSnapshot.NextDose) -> some View {
        WidgetTakeDoseButton(dose: dose, armed: entry.pendingConfirm, tint: tint, surface: .nextDose)
    }

    private var emptyState: some View {
        Text("widget.next_dose.empty")
            .font(.subheadline)
            .foregroundStyle(LAColor.textSecondary)
            .lineLimit(2)
    }

    /// Shown when the snapshot is too old to trust (the
    /// app hasn't refreshed the widget in a long time). Neutral prompt to open
    /// the app; carries no dose, no time, and no action button.
    private var staleState: some View {
        Text("widget.stale.open_app")
            .font(.subheadline)
            .foregroundStyle(LAColor.textSecondary)
            .lineLimit(2)
    }

    // MARK: Lock-Screen accessories (glanceable, non-interactive)

    private var accessoryRectangular: some View {
        WidgetDoseBlock(content: accessoryContent, form: .rectangular, surface: .nextDose)
    }

    /// The dose line of the shared block. A stale snapshot names no dose, and a
    /// settled dose says what the tap did.
    private var accessoryContent: WidgetDoseContent {
        let title = String(localized: "widget.next_dose.header")
        if entry.isStale {
            return .message(
                title: title, symbol: circularSymbol, text: String(localized: "widget.stale.open_app")
            )
        }
        guard let dose = entry.dose else {
            return .message(title: title, symbol: circularSymbol, text: String(localized: "widget.next_dose.empty"))
        }
        // The sentence takes the place of the time, so a settled dose never
        // reads as one still to take.
        if isSaved {
            let saved = isQueued
                ? String(localized: "widget.next_dose.queued")
                : String(localized: "widget.next_dose.recorded")
            return .message(title: title, symbol: circularSymbol, text: saved, detail: dose.medicationName)
        }
        return .open(
            title: title, symbol: circularSymbol, time: clock(dose.scheduledAt), name: dose.medicationName,
            dose: dose.doseText
        )
    }

    private var accessoryCircular: some View {
        ZStack {
            AccessoryWidgetBackground()
            Image(systemName: circularSymbol)
                .font(.title2)
                .widgetLayer(.statusSymbol, in: .nextDose)
        }
        .widgetAccessibilityLabel(accessoryLabel)
    }

    private var circularSymbol: String {
        switch entry.presentation {
        case .stale: "exclamationmark.arrow.circlepath"
        case .empty: "checkmark.circle"
        case .settled: savedSymbol
        case .open: "pills.fill"
        }
    }

    private var accessoryLabel: Text {
        if entry.isStale {
            Text("widget.stale.open_app")
        } else if let dose = entry.dose, isSaved {
            Text("\(Text(dose.medicationName)): \(Text(savedKey))")
        } else if let dose = entry.dose {
            Text("\(Text("widget.next_dose.header")): \(Text(dose.medicationName))")
        } else {
            Text("widget.next_dose.empty")
        }
    }

    /// "fällig um HH:mm" — localised template with the user's short time.
    ///
    /// W-B183 coherence — route the clock through the canonical ``HLTimeFormat``
    /// (resolved from the snapshot's carried preference) instead of a raw
    /// `.formatted(...)` so the widget shows the SAME 12h/24h/auto string the
    /// app does.
    private func dueLine(_ dose: WidgetSnapshot.NextDose) -> String {
        String(
            format: String(localized: "widget.next_dose.due_at"),
            clock(dose.scheduledAt)
        )
    }

    private func clock(_ date: Date) -> String {
        (HLTimeFormat(rawValue: entry.timeFormatRaw) ?? .auto).formatTime(date)
    }
}

private extension View {
    /// Apply an accessibility label without leaking the modifier import
    /// noise into the call site.
    func widgetAccessibilityLabel(_ label: Text) -> some View {
        accessibilityElement().accessibilityLabel(label)
    }
}

/// The "Take" button of an open dose, one for every widget that names one.
struct WidgetTakeDoseButton: View {
    let dose: WidgetSnapshot.NextDose
    let armed: Bool
    let tint: WidgetTint
    let surface: WidgetSurface

    var body: some View {
        Button(
            intent: MarkNextDoseFromWidgetIntent(
                medicationId: dose.medicationId,
                medicationName: dose.medicationName,
                scheduledForEpoch: dose.scheduledAt.timeIntervalSince1970
            )
        ) {
            Label {
                Text(armed ? "la.med.action.taken.confirm" : "med.dose.action.take")
            } icon: {
                Image(systemName: armed ? "checkmark.circle" : "checkmark")
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            // Was `.tint(LAColor.accent) + .buttonStyle(.borderedProminent)`,
            // which rendered white-on-white in dark mode. Now the shared dark-pill
            // (explicit fill/text/border, honouring the armed two-state); the
            // outlined variant where the system drops the hues.
            .widgetTakenPill(pendingConfirm: armed, tint: tint)
        }
        .buttonStyle(.plain)
        .widgetLayer(.actionButton, in: surface)
        .accessibilityLabel(Text(armed ? "la.med.action.taken.confirm" : "med.dose.action.take"))
    }
}
