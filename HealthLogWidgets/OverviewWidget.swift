import SwiftUI
import WidgetKit

/// **"My overview"** (#370, #379): up to three, four or six slots of the
/// person's choice, each opening its own page. It shows what the other
/// widgets show, out of the same snapshot and by the same rules: the dose by
/// the next-dose widget's frames, the readings and rings by theirs.
struct OverviewWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: WidgetKind.overview,
            intent: OverviewWidgetIntent.self,
            provider: OverviewProvider()
        ) { entry in
            OverviewWidgetView(entry: entry)
                .containerBackground(LAColor.surface, for: .widget)
        }
        .configurationDisplayName(Text("widget.overview.title"))
        .description(Text("widget.overview.description"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Timeline

struct OverviewEntry: TimelineEntry {
    let date: Date
    let slots: [WidgetOverviewSlot]
    /// The dose behind the "Take" button, and whether it is armed.
    var dose: WidgetSnapshot.NextDose?
    var isArmed = false
}

struct OverviewProvider: AppIntentTimelineProvider {
    private let store: WidgetSnapshotStore

    init(store: WidgetSnapshotStore = WidgetSnapshotStore()) {
        self.store = store
    }

    func placeholder(in context: Context) -> OverviewEntry {
        entry(
            ids: [],
            family: context.family,
            snapshot: .placeholder,
            dose: NextDoseEntry(date: .now),
            date: .now
        )
    }

    /// None on iPhone and iPad, as in ``LatestMeasurementProvider``.
    func recommendations() -> [AppIntentRecommendation<OverviewWidgetIntent>] {
        []
    }

    func snapshot(for configuration: OverviewWidgetIntent, in context: Context) async -> OverviewEntry {
        let now = Date.now
        return entries(for: configuration, family: context.family, now: now).entries.first
            ?? OverviewEntry(date: now, slots: [])
    }

    func timeline(for configuration: OverviewWidgetIntent, in context: Context) async -> Timeline<OverviewEntry> {
        let plan = entries(for: configuration, family: context.family, now: .now)
        return Timeline(entries: plan.entries, policy: .after(plan.reload))
    }

    /// The next-dose widget's frames and midnight, when a value of today
    /// becomes one of yesterday.
    private func entries(
        for configuration: OverviewWidgetIntent,
        family: WidgetFamily,
        now: Date
    ) -> (entries: [OverviewEntry], reload: Date) {
        let snapshot = store.readForDisplay() ?? .placeholder
        let ids = configuration.slots?.map(\.id) ?? []
        let midnight = WidgetTimelinePolicy.complianceReload(after: now)
        let doses = NextDoseProvider(store: store).plan(now: now)
        let dates = Set(doses.entries.map(\.date) + [now, midnight]).sorted()
        let entries = dates.compactMap { date -> OverviewEntry? in
            guard let dose = doses.entries.last(where: { $0.date <= date }) ?? doses.entries.first else { return nil }
            return entry(ids: ids, family: family, snapshot: snapshot, dose: dose, date: date)
        }
        return (entries, min(doses.reload, midnight))
    }

    static func size(_ family: WidgetFamily) -> WidgetOverviewView<OverviewAction>.Size {
        switch family {
        case .systemMedium: .medium
        case .systemLarge: .large
        default: .small
        }
    }

    private func entry(
        ids: [String],
        family: WidgetFamily,
        snapshot: WidgetSnapshot,
        dose: NextDoseEntry,
        date: Date
    ) -> OverviewEntry {
        let modules = ModuleStateMirror()
        let maximum = Self.size(family).maximum
        let shown = ids.isEmpty
            ? WidgetOverviewPlan.defaults(
                maximum: maximum,
                homeRings: WidgetRingBoard.homeRings(snapshot, isModuleOn: modules.isEnabled),
                hasSteps: snapshot.steps?.ringGoal != nil,
                isMoodOn: modules.isEnabled(.mood),
                isMedicationOn: modules.isEnabled(.medications)
            )
            : ids
        let builder = OverviewSlotBuilder(snapshot: snapshot, dose: dose, modules: modules, now: date)
        var seen = Set<String>()
        let slots = shown.filter { seen.insert($0).inserted }.compactMap(builder.slot)
        return OverviewEntry(
            date: date, slots: Array(slots.prefix(maximum)), dose: dose.dose, isArmed: dose.pendingConfirm
        )
    }
}

// MARK: - Slots

/// Words each slot at one moment, in the words of the widget it comes from.
/// A slot of a module that is switched off is left out.
private struct OverviewSlotBuilder {
    let snapshot: WidgetSnapshot
    let dose: NextDoseEntry
    let modules: ModuleStateMirror
    let now: Date

    private var words: WidgetRingWords {
        .catalog
    }

    func slot(_ id: String) -> WidgetOverviewSlot? {
        switch id {
        case WidgetOverviewPlan.dose:
            return modules.isEnabled(.medications) ? doseSlot(id) : nil
        case WidgetOverviewPlan.latest:
            return reading(
                id, WidgetMetricSelection.resolve(snapshot: snapshot, choice: nil, now: now).reading,
                title: String(localized: "widget.metric.latest"), symbol: "waveform.path.ecg"
            )
        case WidgetOverviewPlan.mood:
            return modules.isEnabled(.mood) ? moodSlot(id) : nil
        case WidgetOverviewPlan.log:
            return WidgetOverviewSlot(
                id: id, symbol: "plus", name: String(localized: "widget.overview.new_entry"),
                value: String(localized: "control.capture.title"), detail: nil, action: .log,
                link: WidgetOverviewPlan.captureLink
            )
        default:
            if let kind = WidgetRingKind(rawValue: id) {
                guard WidgetRingBoard.module(of: kind).map(modules.isEnabled) ?? true else { return nil }
                return WidgetOverviewSlot(ring: WidgetRingBoard.item(kind, snapshot: snapshot, words: words, now: now))
            }
            guard let kindRaw = WidgetOverviewPlan.readingKind(id),
                  let entity = OverviewSlotEntity(id: id, snapshot: snapshot) else { return nil }
            let glance = WidgetMetricSelection.resolve(snapshot: snapshot, choice: kindRaw, now: now).reading
            return reading(id, glance, title: entity.title, symbol: entity.symbol)
        }
    }

    private func clock(_ date: Date) -> String {
        (HLTimeFormat(rawValue: snapshot.timeFormatRaw) ?? .auto).formatTime(date)
    }

    private func day(_ date: Date) -> String {
        WidgetReadingAge.day(for: date, now: now)
    }

    private func reading(
        _ id: String,
        _ reading: WidgetSnapshot.LatestMeasurement?,
        title: String,
        symbol: String
    ) -> WidgetOverviewSlot {
        let link = InsightsLatestMeasurementDeepLink.url(forKindRaw: reading?.kindRaw)
        guard let reading else {
            return WidgetOverviewSlot(id: id, symbol: symbol, name: title, value: nil, detail: words.noValue, link: link)
        }
        let day = day(reading.recordedAt)
        return WidgetOverviewSlot(
            id: id, symbol: reading.symbol, name: reading.title, value: reading.formattedValue, detail: day,
            rowDetail: reading.unit.isEmpty ? day : "\(day), \(reading.unit)", link: link
        )
    }

    private func moodSlot(_ id: String) -> WidgetOverviewSlot {
        let entry = MoodProvider().entry(now: now)
        let name = String(localized: "widget.mood.header")
        let link = URL(string: "healthlog://mood")
        guard let mood = entry.recentMood, mood.isToday(now: now) else {
            return WidgetOverviewSlot(
                id: id, symbol: "face.smiling", name: name, value: nil,
                detail: String(localized: "widget.mood.prompt"), link: link
            )
        }
        return WidgetOverviewSlot(
            id: id, symbol: MoodGlyph.symbol(for: mood.score), name: name, value: MoodGlyph.name(for: mood.score),
            detail: words.today, link: link
        )
    }

    /// The dose as the next-dose widget words it, the button included.
    private func doseSlot(_ id: String) -> WidgetOverviewSlot {
        let header = String(localized: "widget.next_dose.header")
        let link = WidgetRingKind.medications.link
        guard !dose.isStale else {
            return WidgetOverviewSlot(
                id: id, symbol: "exclamationmark.arrow.circlepath", name: header, value: nil,
                detail: String(localized: "widget.stale.open_app"), link: link
            )
        }
        guard let next = dose.dose else {
            return WidgetOverviewSlot(
                id: id, symbol: "pills.fill", name: header,
                value: dose.moment.glance == .stillOpen
                    ? String(localized: "widget.next_dose.still_open") : String(localized: "widget.next_dose.empty"),
                detail: nil, link: link
            )
        }
        let time = clock(next.scheduledAt)
        // The named dose never hides another one that is open.
        let another = dose.moment.isAnotherOpen ? String(localized: "widget.next_dose.another_open") : nil
        if case let .settled(queued) = dose.presentation {
            let saved = queued
                ? String(localized: "widget.next_dose.queued")
                : String(localized: "widget.next_dose.recorded")
            return WidgetOverviewSlot(
                id: id, symbol: queued ? "clock.badge.checkmark" : "checkmark.circle.fill", name: next.medicationName,
                isNamePrivate: true, value: time, detail: another ?? saved, rowDetail: another.map { "\(saved), \($0)" } ?? saved,
                link: link
            )
        }
        let failed = dose.outcome == .notSaved ? String(localized: "widget.next_dose.not_saved") : nil
        let timed = next.doseText.isEmpty ? time : "\(time), \(next.doseText)"
        // A dose of tomorrow, named shortly before midnight, says no day.
        let isTomorrow = next.scheduledAt > now && !Calendar.current.isDate(next.scheduledAt, inSameDayAs: now)
        let overdue = dose.isOverdue ? String(localized: "med.dose.state.overdue") : nil
        return WidgetOverviewSlot(
            id: id, symbol: "pills.fill", name: next.medicationName, isNamePrivate: true, value: time,
            detail: failed ?? another ?? overdue ?? (isTomorrow ? nil : day(next.scheduledAt)),
            rowDetail: failed ?? [overdue, another ?? timed].compactMap(\.self).joined(separator: ", "), action: .take, link: link
        )
    }
}

// MARK: - View

private struct OverviewWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: OverviewEntry

    var body: some View {
        let tint = WidgetTint(renderingMode)
        WidgetOverviewView(
            slots: entry.slots,
            size: OverviewProvider.size(family),
            style: WidgetRingStyle(tint: tint, surface: .overview, opensPages: family != .systemSmall)
        ) { _, action in
            OverviewAction(action: action, dose: entry.dose, isArmed: entry.isArmed, tint: tint)
        }
        // Small knows one tap: its first slot's page.
        .widgetURL(entry.slots.first?.link)
    }
}

/// The control at the end of a line of the large size.
struct OverviewAction: View {
    let action: WidgetOverviewSlot.Action
    let dose: WidgetSnapshot.NextDose?
    let isArmed: Bool
    let tint: WidgetTint

    var body: some View {
        switch action {
        case .take:
            if let dose {
                WidgetTakeDoseButton(dose: dose, armed: isArmed, tint: tint, surface: .overview)
            }
        case .log:
            if let url = WidgetOverviewPlan.captureLink {
                Link(destination: url) {
                    Label("control.capture.title", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .widgetTakenPill(pendingConfirm: false, tint: tint)
                }
                .widgetLayer(.actionButton, in: .overview)
            }
        }
    }
}
