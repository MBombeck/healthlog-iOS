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
        // #368: the kind stays, so a placed widget keeps its place, and
        // without a choice it shows the next dose of all, as before.
        AppIntentConfiguration(
            kind: WidgetKind.nextDose, intent: DoseWidgetIntent.self, provider: NextDoseProvider()
        ) { entry in
            NextDoseWidgetView(entry: entry)
                .containerBackground(LAColor.surface, for: .widget)
        }
        .configurationDisplayName(Text("widget.dose.title"))
        .description(Text("widget.dose.description"))
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryCircular
        ])
    }
}

/// The medications the app wrote for the widgets.
enum DoseMedicationSource {
    static func medications() -> [(id: String, name: String)] {
        WidgetSnapshotStore().read()?.doseDetail?.medications.map { ($0.id, $0.name) } ?? []
    }
}

// MARK: - Timeline entry + provider

/// One frame of the next-dose timeline. `Sendable` (value type of
/// `Sendable` members) so it crosses the nonisolated `TimelineProvider`
/// boundary cleanly under Swift 6 strict concurrency.
struct NextDoseEntry: TimelineEntry {
    let date: Date

    /// What holds from ``date`` on, by the one rule of every dose surface.
    /// Without a dose there is no button: nothing is booked on a slot this
    /// snapshot can no longer vouch for.
    var moment = DoseMoment(glance: .nothing)

    /// Whether the current dose's "Genommen"
    /// button is armed for confirm (first tap landed). When `true` the button
    /// renders "Bestätigen?"; a fresh tap on this state commits the intake.
    /// Read from the App Group pending-confirm marker at timeline-build time;
    /// a stale marker reads `false` so the button auto-reverts.
    var pendingConfirm = false

    /// **W-B183 coherence — the app's resolved `HLTimeFormat` raw value**
    /// carried in the snapshot, so the widget renders the dose time with the
    /// SAME clock (12h / 24h / auto) the app does. Defaults to "AUTO".
    var timeFormatRaw: String = "AUTO"

    /// The medications module is switched off (``WidgetModuleGate``): no dose,
    /// no button, the calm switched-off state.
    var moduleOff = false

    /// What the widget is set to and what stands around the dose (#368).
    var content = PhoneDoseContent()

    /// Whether the "Take" button belongs to this widget.
    var takesDirectly = true

    /// The one decision all four families render.
    var presentation: NextDosePresentation {
        moment.presentation
    }

    var dose: WidgetSnapshot.NextDose? {
        moment.dose
    }

    /// What the last "Taken" tap on this dose did, until the app has written
    /// a newer snapshot (``WidgetDoseOutcomeStore``).
    var outcome: WidgetDoseOutcomeStore.Kind? {
        moment.outcome
    }

    /// The snapshot cannot say what holds now: "open the app".
    var isStale: Bool {
        moment.glance == .unknown
    }

    /// The dose's own time is over, it is still to be taken
    /// (``WidgetSnapshot/NextDose/isOverdue(at:)``).
    var isOverdue: Bool {
        dose?.isOverdue(at: date) ?? false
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

    /// The same entry with the button waiting for the second tap.
    func armed() -> NextDoseEntry {
        var entry = self
        entry.pendingConfirm = true
        return entry
    }
}

extension NextDoseEntry {
    init(date: Date, moment: DoseMoment, snapshot: WidgetSnapshot) {
        self.init(date: date, moment: moment, timeFormatRaw: snapshot.timeFormatRaw)
    }
}

/// Reads the App Group snapshot + builds a refresh timeline. The timeline
/// reloads at the dose's scheduled time (so an overdue → "now" transition
/// repaints) and on a periodic cadence as a backstop; the app also calls
/// `WidgetCenter.reloadTimelines` on every intake change for immediacy.
struct NextDoseProvider: AppIntentTimelineProvider {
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

    /// What `snapshot` says at each moment, by the one rule of every dose
    /// surface (``WidgetSnapshot/doseMoment(at:now:ledger:tap:calendar:)``).
    /// The taps and the confirmation pushes are read once per timeline.
    private func moments(of snapshot: WidgetSnapshot, now: Date) -> (Date) -> DoseMoment {
        let ledger = ResolvedDoseLedger().read()
        let tap = outcomeStore.read()
        return { snapshot.doseMoment(at: $0, now: now, ledger: ledger, tap: tap) }
    }

    func placeholder(in _: Context) -> NextDoseEntry {
        NextDoseEntry(date: .now)
    }

    /// The one frame of a switched-off module: no dose, so no button.
    static func moduleOffEntry(now: Date) -> NextDoseEntry {
        NextDoseEntry(date: now, moduleOff: true)
    }

    /// None on iPhone and iPad, as in ``LatestMeasurementProvider``.
    func recommendations() -> [AppIntentRecommendation<DoseWidgetIntent>] {
        []
    }

    func snapshot(for configuration: DoseWidgetIntent, in _: Context) async -> NextDoseEntry {
        let now = Date.now
        if WidgetModuleGate.isOff(widgetKind: WidgetKind.nextDose) { return Self.moduleOffEntry(now: now) }
        let snapshot = (store.readForDisplay() ?? .placeholder).showing(medicationID: configuration.medicationID)
        let entry = NextDoseEntry(date: now, moment: moments(of: snapshot, now: now)(now), snapshot: snapshot)
        return worded(entry, snapshot: snapshot, configuration: configuration)
    }

    func timeline(for configuration: DoseWidgetIntent, in _: Context) async -> Timeline<NextDoseEntry> {
        let now = Date.now
        // The app reloads every timeline when the module comes back.
        if WidgetModuleGate.isOff(widgetKind: WidgetKind.nextDose) {
            return Timeline(entries: [Self.moduleOffEntry(now: now)], policy: .never)
        }
        let snapshot = (store.readForDisplay() ?? .placeholder).showing(medicationID: configuration.medicationID)
        let plan = plan(now: now, snapshot: snapshot)
        return Timeline(
            entries: plan.entries.map { worded($0, snapshot: snapshot, configuration: configuration) },
            policy: .after(plan.reload)
        )
    }

    /// Puts what the widget is set to around the dose of `entry`.
    private func worded(_ entry: NextDoseEntry, snapshot: WidgetSnapshot, configuration: DoseWidgetIntent) -> NextDoseEntry {
        var entry = entry
        entry.takesDirectly = configuration.takesDirectly && configuration.show == .next
        entry.content = PhoneDoseContent(
            entry.moment, of: snapshot, at: entry.date, show: configuration.show == .taken ? .taken : .next,
            medicationID: configuration.medicationID,
            medication: snapshot.shownName(ofMedication: configuration.medicationID, chosen: configuration.medication?.title)
        )
        return entry
    }

    /// The frames from `now` on and when to build new ones. "My overview"
    /// names the dose by the same frames, so the two never disagree.
    func plan(now: Date, snapshot: WidgetSnapshot? = nil) -> (entries: [NextDoseEntry], reload: Date) {
        let snapshot = snapshot ?? store.readForDisplay() ?? .placeholder
        let moment = moments(of: snapshot, now: now)
        let current = moment(now)
        let dose = current.dose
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
        // M11: every moment at which the rule can say something else has a
        // frame, so the widget is right without the app and without a reload.
        // And midnight has one: the count is of one day, and tomorrow is today.
        let midnight = WidgetTimelinePolicy.complianceReload(after: now)
        let upcoming = Set(snapshot.upcomingFrameDates(after: now) + [midnight])
            .filter { date in !frames.contains { $0.date == date } }
            .map { (date: $0, armed: false) }
        let entries = (frames + upcoming).sorted { $0.date < $1.date }.map { frame in
            let entry = NextDoseEntry(date: frame.date, moment: moment(frame.date), snapshot: snapshot)
            guard frame.armed, entry.dose == dose else { return entry }
            return entry.armed()
        }
        var reload = WidgetTimelinePolicy.nextDoseReload(after: now, scheduledAt: dose?.scheduledAt)
        // A "not saved" note leaves when its window closes.
        if current.outcome == .notSaved, let at = outcomeStore.read()?.at {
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
            } else if saysCount || entry.content.isMedicationGone {
                sentence
            } else if let dose = entry.dose {
                doseTitle(dose)
                if isSaved {
                    savedState
                } else {
                    if entry.takesDirectly { takenButton(dose) }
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
                } else if saysCount || entry.content.isMedicationGone {
                    sentence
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
            if saysCount {
                EmptyView()
            } else if !entry.isStale, entry.dose != nil, isSaved {
                savedState
                    .frame(maxWidth: WidgetMetrics.actionColumnWidth)
            } else if !entry.isStale, entry.takesDirectly, let dose = entry.dose {
                takenButton(dose)
                    .frame(maxWidth: WidgetMetrics.actionColumnWidth)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        WidgetHeader(
            title: Text(saysCount ? "widget.dose.show.taken" : "widget.next_dose.header"), symbol: "pills.fill", surface: .nextDose
        )
    }

    /// Set to "taken today" the widget is a count, without a button.
    private var saysCount: Bool {
        entry.content.show == .taken
    }

    /// The Lock Screen's line in the size of the Home Screen: the count with
    /// what is still to come, or the word on a medication that is gone.
    @ViewBuilder
    private var sentence: some View {
        let line = entry.content.line(at: entry.date, words: words)
        VStack(alignment: .leading, spacing: WidgetMetrics.lineSpacing) {
            if case let .message(text) = line.headline {
                Text(verbatim: text)
                    .font(.headline)
                    .foregroundStyle(LAColor.text)
                    .lineLimit(2)
                    .minimumScaleFactor(WidgetMetrics.messageMinimumScale)
            }
            if let detail = line.detail {
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(LAColor.textSecondary)
                    .lineLimit(1)
            }
        }
        .privacySensitive()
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
            Text(verbatim: entry.content.dueLine(dose, at: entry.date, words: words))
                .font(.caption)
                .foregroundStyle(LAColor.textSecondary)
                .lineLimit(2)
                .minimumScaleFactor(WidgetMetrics.messageMinimumScale)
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
        VStack(alignment: .leading, spacing: WidgetMetrics.lineSpacing) {
            Text(verbatim: entry.content.restText(words))
                .font(.subheadline)
                .foregroundStyle(entry.content.isStillOpen ? LAColor.text : LAColor.textSecondary)
                .lineLimit(2)
                .privacySensitive(entry.content.isDayDone)
            if let count = entry.content.openCount(words) {
                Text(verbatim: count)
                    .font(.caption)
                    .foregroundStyle(LAColor.textSecondary)
                    .lineLimit(1)
                    .privacySensitive()
            }
            // Not due yet, and still open.
            if let ahead = entry.content.ahead {
                Text(verbatim: "\(words.when(ahead.scheduledAt, entry.date)) \(ahead.medicationName)")
                    .font(.caption)
                    .foregroundStyle(LAColor.textSecondary)
                    .lineLimit(1)
                    .privacySensitive()
            }
        }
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
        WidgetDoseBlock(content: entry.content.line(at: entry.date, words: words), form: .rectangular, surface: .nextDose)
    }

    /// Today's doses as a ring around the time of the next one (#368).
    private var accessoryCircular: some View {
        WidgetSmallRing(content: entry.content.ring(at: entry.date, words: words), surface: .nextDose)
    }

    private var words: PhoneDoseContent.Words {
        let format = HLTimeFormat(rawValue: entry.timeFormatRaw) ?? .auto
        return PhoneDoseContent.Words(
            nextDose: String(localized: "widget.next_dose.header"),
            takenToday: String(localized: "widget.dose.show.taken"),
            openApp: String(localized: "widget.stale.open_app"),
            nothingDue: String(localized: "widget.next_dose.empty"),
            stillOpen: String(localized: "widget.next_dose.still_open"),
            anotherOpen: String(localized: "widget.next_dose.another_open"),
            recorded: String(localized: "widget.next_dose.recorded"),
            queued: String(localized: "widget.next_dose.queued"),
            medicationGone: String(localized: "widget.dose.medication.gone"),
            count: { String(localized: "widget.dose.count \($0)") },
            more: { String(localized: "widget.dose.more \($0)") },
            // Through ``HLTimeFormat``, so the widget shows the 12- or 24-hour
            // clock of the app.
            due: { String(format: String(localized: "widget.next_dose.due_at"), format.formatTime($0)) },
            overdue: String(localized: "med.dose.state.overdue"),
            overdueSince: { String(format: String(localized: "widget.next_dose.overdue_since"), $0) },
            taken: { String(localized: "widget.dose.taken_of \($0) \($1)") },
            clock: { format.formatTime($0) },
            ringClock: { WidgetRingClock(format.formatTime($0)) },
            when: { WidgetReadingAge.ahead($0, now: $1, clock: { format.formatTime($0) }) }
        )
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
                Text(armed ? "widget.dose.tap_again" : "med.dose.action.take")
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
