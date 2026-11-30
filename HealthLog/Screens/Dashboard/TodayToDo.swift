import SwiftUI

/// **What a row of "To do today" does** (Alex, 28 Nov 2026): every row is
/// built the same way, title over one meta line, and carries real logic. A
/// tap opens its page as before; pulled to the right it is put off
/// ("Später"), pulled to the left it runs its main action. VoiceOver offers
/// the same as named actions.
enum TodayToDoMain: Equatable {
    /// The next open dose is marked taken through the app's own intake
    /// path ("Genommen").
    case takeNextDose
    /// The row's own action as the server sent it (a check-up opens the
    /// care page; there is no "done" for a check-up in the app).
    case perform(DailyPriorityItem.Action)
    /// A hint with nothing to do is put away on the server.
    case hide(itemKey: String)

    /// The action's name, for VoiceOver and the long-press menu.
    var title: String {
        switch self {
        case .takeNextDose: String(localized: "Taken")
        case let .perform(action): TodayHeroCopy.actionLabel(action.labelKey)
        case .hide: String(localized: "Hide")
        }
    }

    /// The symbol under the row while it is pulled.
    var systemImage: String {
        switch self {
        case .takeNextDose: "checkmark"
        case .perform: "arrow.forward"
        case .hide: "eye.slash"
        }
    }

    /// A taken dose changes the row (the next dose moves up), it does not
    /// take it away.
    var keepsRow: Bool {
        self == .takeNextDose
    }
}

/// What a tap on a row opens.
enum TodayToDoTap: Equatable {
    /// The intake sheet, the app's one way to take a dose.
    case showIntakes
    /// The row's own action.
    case perform(DailyPriorityItem.Action)
}

/// **"Später" on a row of "To do today"**: the row leaves until a sensible
/// time and comes back on its own. A medication comes back after an hour, a
/// check-up and every other row at the start of the next day. Kept on the
/// device (``DailyDigestStore/snoozeToDo(key:until:)``), held over a restart
/// and cleared at sign-out.
enum TodayToDoSnooze {
    enum Span: Equatable {
        /// An hour: a dose stays in view the same day.
        case hour
        /// Until the next day starts.
        case untilTomorrow
    }

    /// How long a medication row stays away.
    static let medicationHold: TimeInterval = 60 * 60

    /// The span of a row: an hour for the medications and a due dose, the
    /// rest of the day for everything else.
    static func span(for entry: TodayMorningPresentation.ToDoEntry) -> Span {
        switch entry {
        case let .fact(row): row.isMedications ? .hour : .untilTomorrow
        case let .hint(item): item.kindToken == .doseWindow ? .hour : .untilTomorrow
        }
    }

    /// When a row put off at `now` comes back.
    static func until(_ span: Span, now: Date, calendar: Calendar = .current) -> Date {
        switch span {
        case .hour:
            return now.addingTimeInterval(medicationHold)
        case .untilTomorrow:
            let today = calendar.startOfDay(for: now)
            return calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(24 * 60 * 60)
        }
    }

    /// The rows that stand: those without a hold that still runs.
    static func visible(
        _ entries: [TodayMorningPresentation.ToDoEntry],
        holds: [String: Date],
        now: Date
    ) -> [TodayMorningPresentation.ToDoEntry] {
        guard !holds.isEmpty else { return entries }
        return entries.filter { entry in
            guard let until = holds[entry.baseID] else { return true }
            return until <= now
        }
    }
}

extension TodayMorningPresentation {
    /// What a tap on the row opens: the medications the intake sheet, a hint
    /// with one action that action. A fact without a page and a hint with
    /// answers open nothing.
    static func tap(for entry: ToDoEntry) -> TodayToDoTap? {
        switch entry {
        case let .fact(row):
            return row.isMedications ? .showIntakes : nil
        case let .hint(item):
            guard case let .wholeCard(action) = PriorityRailCardAffordance.resolve(item.boundedActions) else { return nil }
            return .perform(action)
        }
    }

    /// The row's main action, pulled to the left. A dose that can be taken
    /// is taken ("Genommen"); a hint with one action runs it; a hint with
    /// nothing to do is put away. A row of answers (the coach check-in) has
    /// none: its answers stand under it.
    static func main(for entry: ToDoEntry, canTakeDose: Bool) -> TodayToDoMain? {
        switch entry {
        case let .fact(row):
            return row.isMedications && canTakeDose ? .takeNextDose : nil
        case let .hint(item):
            if item.kindToken == .doseWindow, canTakeDose { return .takeNextDose }
            switch PriorityRailCardAffordance.resolve(item.boundedActions) {
            case let .wholeCard(action): return .perform(action)
            case .buttons: return nil
            case .none: return item.isDismissible ? item.itemKey.map { .hide(itemKey: $0) } : nil
            }
        }
    }

    /// The answers that stand under a row (the coach check-in), else none.
    static func answers(for entry: ToDoEntry) -> [DailyPriorityItem.Action] {
        guard case let .hint(item) = entry,
              case let .buttons(actions) = PriorityRailCardAffordance.resolve(item.boundedActions) else { return [] }
        return actions
    }

    /// The meta line of a row: a fact's value, a hint's text.
    static func meta(for entry: ToDoEntry) -> String? {
        switch entry {
        case let .fact(row): row.detail
        case let .hint(item): item.body
        }
    }

    /// The raw kind of a hint row, for the routes that ask for it.
    static func railKind(for entry: ToDoEntry) -> String {
        if case let .hint(item) = entry { return item.kind }
        return ""
    }

    /// The title of a row.
    static func title(for entry: ToDoEntry) -> String {
        switch entry {
        case let .fact(row): row.title
        case let .hint(item): item.title
        }
    }
}

// MARK: - To do today

/// "To do today": one row per thing, every row built the same way (Alex,
/// 28 Nov 2026): the title over one meta line on the card's reading edge,
/// no symbol, one gap between rows (``HLLayout/homeRowSpacing``). A tap
/// opens the row's page as before; pulled to the right the row is put off
/// ("Später", ``TodayToDoSnooze``), pulled to the left it runs its main
/// action (``TodayToDoMain``: "Genommen" for the next dose, the check-up's
/// page, putting a hint away). A coach check-in keeps its answers under
/// the row. Three rows stand; a centred link under the card unfolds the
/// rest in place. An empty list draws nothing.
struct TodayMorningToDoCard: View {
    let title: String
    let entries: [TodayMorningPresentation.ToDoEntry]
    var coachActionInFlight = false
    /// Whether the next dose can be marked taken from here.
    var canTakeDose = false
    let onCommand: (TodayToDoCommand) -> Void

    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !entries.isEmpty {
            VStack(spacing: HLSpace.xs) {
                HLCard {
                    HLHomeCardStack(verbatim: title) {
                        VStack(alignment: .leading, spacing: HLLayout.homeRowSpacing) {
                            ForEach(TodayMorningPresentation.identifiedToDoEntries(entries, expanded: expanded)) { row in
                                TodayToDoRow(
                                    entry: row.entry,
                                    canTakeDose: canTakeDose,
                                    answersPending: coachActionInFlight,
                                    onCommand: onCommand
                                )
                            }
                        }
                    }
                }
                // The rest moves up after a row leaves; under Reduce Motion
                // it only fades.
                .animation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.3), value: TodayMorningPresentation.ids(entries))
                if TodayMorningPresentation.toDoFolds(entries) {
                    HLLinkButton(
                        expanded ? "daily.morning.toDo.showFewer" : "daily.morning.toDo.showMore",
                        isExpanded: expanded
                    ) {
                        withAnimation(reduceMotion ? nil : HLMotion.spring) { expanded.toggle() }
                    }
                    .accessibilityIdentifier("dashboard.morning.toDo.more")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("dashboard.morning.toDo")
        }
    }
}

/// What a row of "To do today" asks the host to do.
enum TodayToDoCommand {
    /// A tap on the row.
    case open(TodayToDoTap, entry: TodayMorningPresentation.ToDoEntry)
    /// The main action, pulled to the left or named by VoiceOver.
    case main(TodayToDoMain, entry: TodayMorningPresentation.ToDoEntry)
    /// "Später": the row leaves until `span` has passed.
    case later(TodayMorningPresentation.ToDoEntry, TodayToDoSnooze.Span)
    /// One of a check-in's answers.
    case answer(DailyPriorityItem, DailyPriorityItem.Action)
}

/// One row of "To do today": title over meta line, the tap, the two swipes.
struct TodayToDoRow: View {
    let entry: TodayMorningPresentation.ToDoEntry
    var canTakeDose = false
    var answersPending = false
    let onCommand: (TodayToDoCommand) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var main: TodayToDoMain? {
        TodayMorningPresentation.main(for: entry, canTakeDose: canTakeDose)
    }

    var body: some View {
        content
            // The tap target reaches half the row gap above and below, so a
            // row of two short lines still takes a finger.
            .contentShape(Rectangle().inset(by: -HLLayout.homeRowSpacing / 2))
            .hlSwipeActions(
                leading: HLSwipeAction(Text("daily.action.later"), systemImage: "clock") {
                    onCommand(.later(entry, TodayToDoSnooze.span(for: entry)))
                },
                trailing: main.map { main in
                    HLSwipeAction(Text(verbatim: main.title), systemImage: main.systemImage, keepsRow: main.keepsRow) {
                        onCommand(.main(main, entry: entry))
                    }
                }
            )
            .accessibilityIdentifier("dashboard.morning.toDo.row")
    }

    @ViewBuilder
    private var content: some View {
        let answers = TodayMorningPresentation.answers(for: entry)
        if !answers.isEmpty, case let .hint(item) = entry {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                labels
                HLButtonRow(size: .small) {
                    ForEach(Array(answers.enumerated()), id: \.offset) { _, action in
                        HLButton(Text(verbatim: TodayHeroCopy.actionLabel(action.labelKey)), variant: .secondary) {
                            onCommand(.answer(item, action))
                        }
                        .disabled(action.href == nil && answersPending)
                    }
                }
            }
            .accessibilityElement(children: .contain)
        } else if let tap = TodayMorningPresentation.tap(for: entry) {
            SwipeAwareButton { onCommand(.open(tap, entry: entry)) } label: { labels }
                .hlPressable()
                .accessibilityElement(children: .combine)
        } else {
            labels
                .accessibilityElement(children: .combine)
        }
    }

    /// Title and meta line. A meta line takes two lines before it ends in
    /// "…"; at the accessibility sizes nothing is cut.
    private var labels: some View {
        let limits = PriorityRailCard.LineLimits.resolve(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        return HLHomeRowLabels(
            title: TodayMorningPresentation.title(for: entry),
            meta: TodayMorningPresentation.meta(for: entry),
            titleLineLimit: limits.title,
            metaLineLimit: limits.body
        )
    }
}
