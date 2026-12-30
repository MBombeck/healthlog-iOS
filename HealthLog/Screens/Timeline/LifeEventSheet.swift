import SwiftUI

/// Which life event the sheet edits.
enum LifeEventEditTarget: Identifiable, Equatable {
    /// A new one, on this day (`YYYY-MM-DD`).
    case new(day: String)
    case edit(id: String)

    var id: String {
        switch self {
        case .new: "new"
        case let .edit(id): id
        }
    }
}

/// Add or edit a life event: a move, a birth, a new job, a loss. The date is
/// as exact as the person knows it, a day, a month or a year. An edit reads
/// the event first, because the timeline's mark carries neither its note nor
/// its kind in full. Delete stands at the foot and asks first; the server
/// has no way back for it.
struct LifeEventSheet: View {
    @Environment(\.dismiss) private var dismiss

    let events: TimelineLifeEvents
    let target: LifeEventEditTarget
    /// The timeline changed and is to be read again.
    let changed: @MainActor () async -> Void

    @State private var draft: LifeEventDraft?
    @State private var initial: LifeEventDraft?
    @State private var event: LifeEvent?
    @State private var filing = RecordFiling<LifeEventWrite, LifeEvent>()
    @State private var error: String?
    @State private var isMissing = false

    init(events: TimelineLifeEvents, target: LifeEventEditTarget, changed: @escaping @MainActor () async -> Void) {
        self.events = events
        self.target = target
        self.changed = changed
        if case let .new(day) = target {
            let start = LifeEventDraft(day: day)
            _draft = State(initialValue: start)
            _initial = State(initialValue: start)
        }
    }

    private var isNew: Bool {
        if case .new = target { return true }
        return false
    }

    var body: some View {
        HLSheetScaffold(
            isNew ? "lifeEvents.add" : "lifeEvents.edit",
            action: isNew
                ? .add(isEnabled: draft?.canSave == true) { await save() }
                : .save(isEnabled: draft?.canSave == true) { await save() },
            isDirty: draft != initial
        ) {
            Form {
                if let draft {
                    whatSection(draft)
                    whenSection(draft)
                    noteSection
                    if let event { deleteSection(event) }
                } else if isMissing {
                    HLEmptyState(icon: TimelineWording.symbol(forLane: .life), title: "lifeEvents.notFound")
                        .hlFreeAreaListRow()
                } else {
                    HLAsyncListSkeletonRows()
                }
                if let error {
                    Section { HLFormErrorText(error) }
                        .hlFormRowSurface()
                }
            }
            .hlPageMargins()
            .accessibilityIdentifier("lifeEvents.sheet")
        }
        .task { await loadEvent() }
    }

    // MARK: - Fields

    private func whatSection(_ draft: LifeEventDraft) -> some View {
        Section {
            HLFormField("lifeEvents.fields.title") {
                TextField(
                    text: text(\.title, limit: LifeEventDraft.titleLimit),
                    prompt: Text("lifeEvents.fields.titlePlaceholder")
                ) { Text("lifeEvents.fields.title") }
                    .accessibilityIdentifier("lifeEvents.field.title")
            }
            HLFormPicker(
                "lifeEvents.fields.category",
                selection: bind(\.category, fallback: nil),
                options: (draft.category == nil ? [nil] : []) + LifeEventCategory.allCases.map(Optional.some)
            ) { category in
                category.map { Text(verbatim: $0.label) } ?? Text("lifeEvents.fields.choose")
            }
            .accessibilityIdentifier("lifeEvents.field.category")
        }
        .hlFormRowSurface()
    }

    private func whenSection(_ draft: LifeEventDraft) -> some View {
        Section {
            HLAdaptiveSegmentedPicker(
                "lifeEvents.fields.precision",
                selection: Binding(get: { draft.precision }, set: { self.draft?.setPrecision($0) }),
                labels: ["lifeEvents.precision.DAY", "lifeEvents.precision.MONTH", "lifeEvents.precision.YEAR"]
            ) {
                Text("lifeEvents.precision.DAY").tag(LifeEventPrecision.day)
                Text("lifeEvents.precision.MONTH").tag(LifeEventPrecision.month)
                Text("lifeEvents.precision.YEAR").tag(LifeEventPrecision.year)
            }
            LifeEventDateRows(
                title: "lifeEvents.fields.when",
                precision: draft.precision,
                key: Binding(get: { draft.start }, set: { self.draft?.setStart($0) })
            )
            HLSettingsToggleRow(
                title: "lifeEvents.fields.isPeriod",
                description: nil,
                isOn: Binding(get: { draft.end != nil }, set: { self.draft?.setEnd($0 ? draft.start : nil) }),
                accessibilityID: "lifeEvents.field.isPeriod"
            )
            if let end = draft.end {
                LifeEventDateRows(
                    title: "lifeEvents.fields.endDate",
                    precision: draft.precision,
                    key: Binding(get: { end }, set: { self.draft?.setEnd($0) })
                )
            }
        } footer: {
            if draft.endsBeforeStart {
                Text("lifeEvents.errors.endBeforeStart")
            }
        }
        .hlFormRowSurface()
    }

    private var noteSection: some View {
        Section {
            HLFormField("lifeEvents.fields.note") {
                TextField(text: text(\.note, limit: LifeEventDraft.noteLimit), prompt: Text("Optional"), axis: .vertical) {
                    Text("lifeEvents.fields.note")
                }
                .lineLimit(2 ... 8)
                .accessibilityIdentifier("lifeEvents.field.note")
            }
        } footer: {
            Text("lifeEvents.privacy")
        }
        .hlFormRowSurface()
    }

    private func deleteSection(_ event: LifeEvent) -> some View {
        Section {
            HLDeleteButton(
                "lifeEvents.delete",
                form: .row,
                action: .confirmed(title: "lifeEvents.deleteConfirm.title", message: "lifeEvents.deleteConfirm.body") {
                    await delete(event)
                }
            )
            .accessibilityIdentifier("lifeEvents.delete")
        }
        .hlFormRowSurface()
    }

    private func bind<Value>(_ path: WritableKeyPath<LifeEventDraft, Value>, fallback: Value) -> Binding<Value> {
        Binding(get: { draft?[keyPath: path] ?? fallback }, set: { draft?[keyPath: path] = $0 })
    }

    private func text(_ path: WritableKeyPath<LifeEventDraft, String>, limit: Int) -> Binding<String> {
        Binding(
            get: { draft?[keyPath: path] ?? "" },
            set: { draft?[keyPath: path] = String($0.prefix(limit)) }
        )
    }

    // MARK: - Read and write

    private func loadEvent() async {
        guard case let .edit(id) = target, draft == nil else { return }
        guard let found = await events.event(id: id) else {
            isMissing = !Task.isCancelled
            return
        }
        event = found
        let start = LifeEventDraft(found)
        initial = start
        draft = start
    }

    /// `true` when the event went out and the sheet may close.
    private func save() async -> Bool {
        error = nil
        guard let draft else { return false }
        let outcome: TimelineLifeEvents.Outcome = if let event {
            if let patch = draft.patch(for: event) { await events.update(id: event.id, patch) } else { .held }
        } else if let body = draft.createBody() {
            await file(body, of: draft)
        } else {
            .held
        }
        return await settle(outcome)
    }

    /// Files a new event; one an earlier try had filed is brought to `draft`.
    private func file(_ body: LifeEventWrite, of draft: LifeEventDraft) async -> TimelineLifeEvents.Outcome {
        var outcome = TimelineLifeEvents.Outcome.held
        _ = await filing.save(body) { body, attempt in
            var landed: LifeEvent?
            outcome = await events.create(body, attempt: attempt) { landed = $0 }
            return landed
        } amend: { landed in
            guard let patch = draft.patch(for: landed) else { return nil }
            outcome = await events.update(id: landed.id, patch)
            return outcome == .done ? landed : nil
        }
        return outcome
    }

    private func delete(_ event: LifeEvent) async {
        error = nil
        if await settle(events.delete(id: event.id)) { dismiss() }
    }

    private func settle(_ outcome: TimelineLifeEvents.Outcome) async -> Bool {
        switch outcome {
        case .done:
            // The page reads again behind the closing sheet.
            Task { await changed() }
            return true
        case .held:
            return false
        case let .failed(sentence):
            error = sentence
            return false
        }
    }
}

/// One date at its precision: the system's date picker for a day, a month and
/// a year, or a year alone.
private struct LifeEventDateRows: View {
    let title: LocalizedStringKey
    let precision: LifeEventPrecision
    @Binding var key: String

    var body: some View {
        switch precision {
        case .day:
            DatePicker(
                selection: Binding(
                    get: { CalendarDate.localDay(key, calendar: .current) ?? .now },
                    set: { key = CalendarDate.key(forPicked: $0, calendar: .current) }
                ),
                in: Self.dayRange,
                displayedComponents: [.date]
            ) {
                HLRowTitle(title)
            }
        case .month:
            HLFormPicker(
                title,
                selection: Binding(get: { parts.month }, set: { key = Self.key(year: parts.year, month: $0) }),
                options: Array(1 ... 12)
            ) { month in
                Text(verbatim: HLDateFormat.month(
                    TimelineDay.date(TimelineDay.number(year: 2000, month: month, day: 1)), abbreviated: false
                ))
            }
            yearPicker("lifeEvents.precision.YEAR")
        case .year:
            yearPicker(title)
        }
    }

    private func yearPicker(_ title: LocalizedStringKey) -> some View {
        HLFormPicker(
            title,
            selection: Binding(get: { parts.year }, set: { key = Self.key(year: $0, month: parts.month) }),
            options: LifeEventDraft.years(including: parts.year)
        ) { year in
            Text(verbatim: String(year))
        }
    }

    private static func key(year: Int, month: Int) -> String {
        TimelineDay.key(TimelineDay.number(year: year, month: month, day: 1))
    }

    private var parts: TimelineDay.Parts {
        TimelineDay.components(TimelineDay.number(key) ?? 0)
    }

    private static var dayRange: ClosedRange<Date> {
        let first = TimelineDay.number(year: LifeEventDraft.firstYear, month: 1, day: 1)
        let last = TimelineDay.number(year: LifeEventDraft.lastYear(), month: 12, day: 31)
        return TimelineDay.date(first) ... TimelineDay.date(last)
    }
}
